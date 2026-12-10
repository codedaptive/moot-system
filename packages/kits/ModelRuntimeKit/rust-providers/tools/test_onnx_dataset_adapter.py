"""Pure input-framing proof; no torch, ONNX session, or model weights loaded."""
import json
import os
import unittest
from pathlib import Path
from export_llmlingua_onnx import frame_tested_ids, DATASET_ADAPTER_VERSION


class DatasetAdapterTest(unittest.TestCase):
    def test_paired_upstream_inputs(self):
        root = Path(os.environ['LLMLINGUA_DATASET_FIXTURES'])
        for family, filename in [
            ('mbert', 'mbert-paired-upstream.json'),
            ('xlmr', 'xlmr-paired-upstream.json'),
            ('mbert', 'mbert-boundary-paired-upstream.json'),
        ]:
            fixture = json.loads((root / filename).read_text())
            for call in fixture['calls']:
                request = call['request']
                ids = request['input_ids']
                mask = request['attention_mask']
                active = sum(mask)
                # Full 512 input has BOS plus 511 content and no EOS.
                content = ids[1:active if active == 512 else active - 1]
                self.assertEqual(frame_tested_ids(content, family), (ids, mask))
        self.assertEqual(DATASET_ADAPTER_VERSION, '2')


if __name__ == '__main__':
    unittest.main()
