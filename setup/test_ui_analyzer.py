"""The Trick Analyzer's pieces land in ui.json the way cl_flickit.lua reads them."""
import tempfile, unittest
from pathlib import Path
from unittest import mock

import ui


class AnalyzerTest(unittest.TestCase):
    def test_pieces_become_shapes_and_label(self):
        with tempfile.TemporaryDirectory() as tmp:
            cache = Path(tmp)
            (cache / 'a.rgba').write_bytes(bytes(4 * 4 * 4))
            tex = {'resource_name': 'gesture_item_textures\\6.Texture', 'width': 4, 'height': 4, 'rgba': 'a.rgba'}
            backer = dict(tex, resource_name='trickanalyser_textures\\1.Texture')
            rect = [[-1, -1, 0, 0], [1, -1, 1, 0], [1, 1, 1, 1], [-1, 1, 0, 1]]
            shapes = {'ta_backer': [(backer, rect, '1')], 'ta_well': [(tex, rect, '129')],
                      'g_ollie_kickflip': [(tex, rect, '6')], 'g_empty': []}
            label = ('ID_CAC_RIGHTANALOG_ABBREVIATION', 28.125, 22.8, 12.0, '#ff778594')
            made = {'shapes': {}, 'textures': {}}

            def add_texture(name, raw, width, height, hd=None):
                made['textures'][name] = hd
                return name

            with mock.patch.object(ui, 'analyzer_pieces', return_value=(shapes, label)):
                ui.add_analyzer(made, add_texture, cache, lambda *_: None)
            self.assertEqual(made['shapes']['g_ollie_kickflip'][0]['tex'], 'gi6')
            self.assertEqual(made['shapes']['ta_backer'][0]['tex'], 'ta1')
            self.assertNotIn('g_empty', made['shapes'])
            self.assertEqual(made['textures']['ta1'], ui.HD_ANALYZER)
            self.assertEqual(made['textures']['gi129'], 'ui/controls/gesture_item/129.png')
            self.assertEqual(made['analyzer']['label_x'], 28.12)


if __name__ == '__main__':
    unittest.main()
