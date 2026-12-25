import importlib.util
import pathlib
import shutil
import struct
import subprocess
import sys
import tempfile
import unittest
from unittest import mock

SCRIPTS = pathlib.Path(__file__).resolve().parents[2] / 'scripts'
spec = importlib.util.spec_from_file_location('build_dmg_background', SCRIPTS / 'build-dmg.py')
dmg = importlib.util.module_from_spec(spec)
spec.loader.exec_module(dmg)
background = dmg.background

YELLOW = (0xFF, 0xDF, 0x24)
WHITE = (0xFF, 0xFF, 0xFF)


def png_size(path):
    return struct.unpack('>II', path.read_bytes()[16:24])


def pixel(png, x, y):
    """Colour at (x, y) from the top left, read through an uncompressed BMP copy."""
    bmp = png.with_suffix('.bmp')
    subprocess.run(['sips', '-s', 'format', 'bmp', str(png), '--out', str(bmp)], check=True, capture_output=True)
    data = bmp.read_bytes()
    offset = struct.unpack_from('<I', data, 10)[0]
    width, height = struct.unpack_from('<ii', data, 18)
    step = struct.unpack_from('<H', data, 28)[0] // 8
    row = height - 1 - y if height > 0 else y
    start = offset + row * ((width * step + 3) // 4 * 4) + x * step
    return tuple(reversed(data[start:start + 3]))


class IconPositionTests(unittest.TestCase):
    def test_the_disk_image_places_icons_at_the_background_centres(self):
        builder, seen = mock.Mock(), {}
        builder.build_dmg.side_effect = lambda *args, settings: seen.update(settings)
        with tempfile.TemporaryDirectory(prefix='dilated-dmg-test-') as temporary, \
                mock.patch.object(dmg, 'ensure_dmgbuild', return_value=builder), \
                mock.patch.object(background, 'main'), \
                mock.patch.object(dmg, 'render_volume_icon', return_value='icon'), \
                mock.patch.multiple(background, APP_X=11, APPS_X=22, ICON_Y=33):
            dmg.build_dmg(pathlib.Path(temporary) / 'Dilated.app', pathlib.Path(temporary) / 'out.dmg')
        self.assertEqual(seen['icon_locations'], {'Dilated.app': (11, 33), 'Applications': (22, 33)})


@unittest.skipUnless(sys.platform == 'darwin' and shutil.which('swiftc'), 'needs the Swift toolchain')
class RenderTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='dilated-background-test-')
        self.addCleanup(temporary.cleanup)
        self.output = pathlib.Path(temporary.name)

    def render(self):
        with mock.patch.object(background.sys, 'argv', ['background.py', str(self.output)]):
            background.main()

    def test_both_scales_and_the_combined_tiff_are_written(self):
        self.render()
        self.assertEqual(png_size(self.output / 'background.png'), (660, 400))
        self.assertEqual(png_size(self.output / 'background@2x.png'), (1320, 800))
        self.assertGreater((self.output / 'background.tiff').stat().st_size, 0)

    def test_the_capsule_follows_the_icon_centres(self):
        for centres in [{}, {'APP_X': 130, 'APPS_X': 410, 'ICON_Y': 290}]:
            with self.subTest(**centres), mock.patch.dict(vars(background), centres):
                self.render()
                middle = (background.APP_X + background.APPS_X) // 2
                image = self.output / 'background.png'
                self.assertEqual(pixel(image, middle - 36, background.ICON_Y), YELLOW)
                self.assertEqual(pixel(image, middle - 36, background.ICON_Y - 40), WHITE)

    def test_a_missing_or_unreadable_font_fails_without_an_image(self):
        broken = self.output / 'broken.ttf'
        broken.write_bytes(b'not a font')
        for font in [self.output / 'missing.ttf', broken]:
            with self.subTest(font=font.name), mock.patch.object(background, 'FONT', font):
                with self.assertRaisesRegex(RuntimeError, f"can't load the headline font at .*{font.name}"):
                    self.render()
                self.assertFalse((self.output / 'background.png').exists())


if __name__ == '__main__':
    unittest.main()
