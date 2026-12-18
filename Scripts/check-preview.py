"""Run the standalone demo with networking disabled at four screen sizes."""
import os
from pathlib import Path
from time import monotonic

from playwright.sync_api import expect, sync_playwright

ROOT = Path(__file__).resolve().parent.parent
DEMO = (ROOT / "Preview/Senvo.html").as_uri()
OUTPUT = ROOT / ".build/preview"


def check(browser, width, height):
    page = browser.new_page(
        viewport={"width": width, "height": height},
        reduced_motion="reduce" if width == 360 else "no-preference",
        offline=True,
    )
    page.set_default_timeout(8000)
    page.set_default_navigation_timeout(30000)
    errors = []
    page.on("pageerror", lambda error: errors.append(str(error)))
    page.on("request", lambda req: errors.append(req.url)
            if req.url.startswith(("http://", "https://")) else None)
    find = page.locator

    def click(action):
        find(f'[data-do="{action}"]:visible').first.click()

    started = monotonic()
    page.goto(DEMO)
    expect(find(".mail")).to_have_count(10)
    print(f"{width}×{height} inbox ready in {monotonic() - started:.2f}s", flush=True)
    page.screenshot(path=str(OUTPUT / f"preview-{width}.png"))
    page.keyboard.press("2")
    assert 0 < find(".mail").count() < 10
    page.keyboard.press("1")
    expect(find(".mail")).to_have_count(10)

    if width >= 900:
        page.keyboard.down("v")
        expect(find(".voicebox")).to_be_visible()
        page.keyboard.up("v")
    else:
        click("voice")
        expect(find(".voicebox")).to_be_visible()
        click("done")
    expect(find("#edit")).to_be_visible()
    assert "Thursday" in find("#edit").input_value()
    click("apply")
    draft = "Thursday works. <em>what’s on the agenda?</em>"
    find("#edit").fill(draft)
    click("send")
    expect(find("#copy")).to_have_text(draft)
    expect(find("#addr")).to_contain_text("jamie@studio.example")
    expect(find("#addr")).to_contain_text("sarah@studio.example")
    expect(find("#copy em")).to_have_count(0)
    page.screenshot(path=str(OUTPUT / f"review-{width}.png"), animations="disabled")
    click("close")
    expect(find("#edit")).to_have_value(draft)
    click("send")
    click("confirm")
    expect(find(".sent").last).to_contain_text(draft)
    expect(find(".sent em")).to_have_count(0)
    click("back")
    click("theme")
    click("palette")
    find("#query").fill("trail")
    page.keyboard.press("Enter")
    expect(find("#letter")).to_contain_text("trail")
    assert not errors, errors
    page.close()
    print(f"{width} passed", flush=True)


if __name__ == "__main__":
    OUTPUT.mkdir(parents=True, exist_ok=True)
    with sync_playwright() as playwright:
        chromium = playwright.chromium.launch(executable_path=os.getenv("CHROME_BIN"))
        try:
            for size in [(1440, 900), (1024, 768), (390, 844), (360, 730)]:
                check(chromium, *size)
        finally:
            chromium.close()
