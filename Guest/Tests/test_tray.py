import unittest

from tray import foreground, missing


class TrayTests(unittest.TestCase):
    def test_foreground_in_bottom_right_region(self):
        class Frame:
            def rgb(self, x, y):
                # A bright background, one near-background pixel, two ink
                # pixels at the threshold and one outside the button.
                shade = {(1714, 1079): 0, (1715, 1079): 153,
                         (1716, 1078): 152, (1717, 1079): 152}.get((x, y), 200)
                return shade, shade, shade

        region = {"x": 1715, "y": 1078, "width": 3, "height": 2}
        self.assertEqual(foreground(Frame(), region), 2)

    def test_blank_in_both_captures_is_not_a_match(self):
        self.assertTrue(missing(0, 0))

    def test_clipped_glyphs_after_hover(self):
        # Measured foreground counts on a 150% DPI taskbar. In each case
        # the surviving pixels still had the full contrast of a good glyph.
        for frame, isolated in ((11, 46), (27, 132), (141, 286), (139, 186)):
            with self.subTest(frame=frame):
                self.assertTrue(missing(frame, isolated))

    def test_whole_chevron_and_changing_clock(self):
        self.assertFalse(missing(46, 46))
        self.assertFalse(missing(488, 503))


if __name__ == "__main__":
    unittest.main()
