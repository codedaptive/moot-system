use super::conformance::open_gated;
use observer_sink::StatsStore;
use std::sync::{Arc, Barrier};

#[test]
fn concurrent_open_and_monitoring_off_preserve_user_choice() {
    for round in 0..50 {
        let path = std::env::temp_dir().join(format!("observer-open-race-{}.sqlite", uuid::Uuid::new_v4()));
        let path = path.to_str().unwrap();
        let setter = StatsStore::new(path).expect("new setter");
        setter.open().expect("open setter");
        let conn = open_gated(path);
        conn.execute_batch("UPDATE control SET value = '0' WHERE key = 'monitoring';\
                            UPDATE control SET value = 'default' WHERE key = 'monitoring_source';")
            .expect("prepare control rows");
        drop(conn);
        let opener = StatsStore::new(path).expect("new opener");
        let barrier = Arc::new(Barrier::new(2));
        std::thread::scope(|scope| {
            let start = Arc::clone(&barrier);
            let opener = &opener;
            let opening = scope.spawn(move || {
                start.wait();
                opener.open()
            });
            let setting = scope.spawn(|| {
                barrier.wait();
                setter.set_monitoring_enabled(false)
            });
            opening.join().unwrap().expect("concurrent open");
            setting.join().unwrap().expect("concurrent set off");
        });
        let conn = open_gated(path);
        for (key, expected) in [("monitoring", "0"), ("monitoring_source", "user")] {
            let value: String = conn.query_row("SELECT value FROM control WHERE key = ?1", [key], |row| row.get(0)).unwrap();
            assert_eq!(value, expected, "round {round}, key {key}");
        }
        drop(conn);
        opener.close().unwrap();
        setter.close().unwrap();
        drop(opener);
        drop(setter);
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{path}{suffix}"));
        }
    }
}

#[test]
fn concurrent_opens_preserve_settled_off_rows() {
    for source in ["user", "unknown"] {
        let path = std::env::temp_dir().join(format!("observer-open-settled-{}.sqlite", uuid::Uuid::new_v4()));
        let path = path.to_str().unwrap();
        let seed = StatsStore::new(path).expect("new seed store");
        seed.open().expect("open seed store");
        let conn = open_gated(path);
        conn.execute("UPDATE control SET value = '0' WHERE key = 'monitoring'", []).unwrap();
        conn.execute("UPDATE control SET value = ?1 WHERE key = 'monitoring_source'", [source]).unwrap();
        drop(conn);
        let stores: Vec<_> = (0..4).map(|_| StatsStore::new(path).unwrap()).collect();
        let barrier = Barrier::new(stores.len());
        std::thread::scope(|scope| {
            let handles: Vec<_> = stores.iter().map(|store| {
                let barrier = &barrier;
                scope.spawn(move || {
                    barrier.wait();
                    store.open()
                })
            }).collect();
            for handle in handles {
                handle.join().unwrap().expect("concurrent open");
            }
        });
        let conn = open_gated(path);
        for (key, expected) in [("monitoring", "0"), ("monitoring_source", source)] {
            let value: String = conn.query_row("SELECT value FROM control WHERE key = ?1", [key], |row| row.get(0)).unwrap();
            assert_eq!(value, expected, "source {source}, key {key}");
        }
        drop(conn);
        for store in &stores { store.close().unwrap(); }
        seed.close().unwrap();
        drop(stores);
        drop(seed);
        for suffix in ["", "-wal", "-shm"] {
            let _ = std::fs::remove_file(format!("{path}{suffix}"));
        }
    }
}
