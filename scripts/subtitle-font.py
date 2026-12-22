"""Generate the private libass fallback from the bundled OFL font. Requires fonttools."""
from pathlib import Path

from fontTools.ttLib import TTFont

folder = Path(__file__).resolve().parents[1] / "Vendor" / "SubtitleFonts"
font = TTFont(folder / "NotoSansCJKsc-Regular.otf", recalcTimestamp=False)
for record in font["name"].names:
    if record.nameID in (1, 3, 4, 6, 16):
        label = "ComicViewCJK-Regular" if record.nameID == 6 else "ComicView CJK"
        record.string = label.encode(record.getEncoding())

# VLC's Apple libass decoder requests this specific fallback family. libass
# searches all localized family names. Keep this alias out of UIAppFonts.
font["name"].setName("Helvetica Neue", 1, 3, 1, 0x0C09)
font.save(folder / "ComicViewCJK.otf")
