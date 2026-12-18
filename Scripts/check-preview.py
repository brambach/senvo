"""Optional offline smoke tests for Preview/Senvo.html. Requires Playwright for Python."""
import os

from pathlib import Path
from playwright.sync_api import sync_playwright,expect
os.chdir(Path(__file__).resolve().parent.parent)
Path(".build/preview").mkdir(parents=True,exist_ok=True)
with sync_playwright() as p:
 browser=p.chromium.launch(executable_path=os.environ.get("CHROME_BIN"), headless=True, args=['--disable-dev-shm-usage'])
 for width,height in [(1440,900),(1024,768),(390,844),(360,730)]:
  pg=browser.new_page(viewport={'width':width,'height':height},reduced_motion='reduce' if width==360 else 'no-preference',offline=True)
  pg.set_default_timeout(4500)
  errors=[]
  pg.on('pageerror',lambda exc:errors.append(str(exc)))
  pg.on('request',lambda req: errors.append(req.url) if req.url.startswith(('http://','https://')) else None)
  pg.goto(Path("Preview/Senvo.html").resolve().as_uri())
  pg.screenshot(path=f".build/preview/preview-{width}.png")
  assert pg.locator('.mail').count()>=8
  L=pg.locator
  c=lambda do:L('[data-do="'+do+'"]:visible').first.click()
  pg.keyboard.press("2")
  assert L('.mail').count()<10
  pg.keyboard.press('1')
  if width>=900:
   pg.keyboard.down("v")
   expect(L('.voicebox')).to_be_visible()
   pg.keyboard.up("v")
  else:
   c("voice")
   expect(L('.voicebox')).to_be_visible()
   c("done")
  expect(L('#edit')).to_be_visible()
  assert 'Thursday' in L('#edit').input_value()
  c("apply")
  L('#edit').fill('Thursday works. <em>what’s on the agenda?</em>')
  c('send')
  expect(L('#copy')).to_have_text('Thursday works. <em>what’s on the agenda?</em>')
  assert 'sarah' in L('#addr').inner_text()
  assert L('#copy em').count()==0
  pg.wait_for_timeout(350)
  pg.screenshot(path=f".build/preview/review-{width}.png")
  c('close')
  expect(L('#edit')).to_be_visible()
  c('send')
  c('confirm')
  expect(L('.sent').last).to_contain_text('Thursday works.')
  assert L('.sent em').count()==0
  c('back')
  c('theme')
  c('palette')
  L('#query').fill("trail")
  pg.keyboard.press('Enter')
  expect(L("#letter")).to_contain_text("trail")
  assert not errors,errors
  print(width,'passed')
  pg.close()
 browser.close()
