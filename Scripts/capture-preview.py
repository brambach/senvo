"""Refresh the README from Senvo's offline web demo. Run from the project root."""
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

from playwright.sync_api import sync_playwright, expect


def shoot(page, target):
    page.screenshot(path=str(target), type="jpeg", quality=93)


def main():
    source = Path("Preview/Senvo.html").resolve().as_uri()
    media = Path("Docs/Media")
    media.mkdir(exist_ok=True)
    with sync_playwright() as playwright, TemporaryDirectory() as temp:
        browser = playwright.chromium.launch(executable_path=os.getenv("CHROME_BIN"))
        page = browser.new_page(viewport={"width": 1440, "height": 900}, offline=True)
        page.goto(source)
        page.wait_for_timeout(500)
        expect(page.locator(".mail")).to_have_count(10)
        shoot(page, media / "inbox.jpg")
        theme = page.locator('[data-do="theme"]')
        theme.click()
        page.wait_for_timeout(500)
        shoot(page, media / "night.jpg")
        theme.click()
        page.wait_for_timeout(500)
        frame = 0

        def record(count):
            nonlocal frame
            for _ in range(count):
                shoot(page, Path(temp) / f"{frame:03}.jpg")
                frame += 1
                page.wait_for_timeout(30)

        record(10)
        page.keyboard.down("v")
        expect(page.locator(".voicebox")).to_be_visible()
        record(32)
        page.keyboard.up("v")
        expect(page.locator("#edit")).to_be_visible()
        record(16)
        page.locator('[data-do="apply"]').click()
        record(10)
        page.locator("#send").click()
        expect(page.locator("#addr")).to_contain_text("jamie@studio.example")
        record(19)
        page.locator('[data-do="confirm"]').click()
        expect(page.locator(".sent").last).to_contain_text("Thursday")
        record(12)
        page.locator("#back").click()
        record(6)
        browser.close()
        filters = ("scale=928:-2:flags=lanczos,split[a][b];"
                   "[a]palettegen=stats_mode=full[p];"
                   "[b][p]paletteuse=dither=bayer:bayer_scale=3:diff_mode=rectangle")
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-framerate", "10", "-i",
                        f"{temp}/%03d.jpg", "-filter_complex", filters, "-loop", "0",
                        str(media / "reply.gif")], check=True)


if __name__ == "__main__":
    main()
