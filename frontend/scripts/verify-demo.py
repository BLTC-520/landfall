#!/usr/bin/env python3
"""Exercise the hosted demo the way a judge / presenter would."""
from pathlib import Path

from playwright.sync_api import sync_playwright

URL = "http://127.0.0.1:4173/"
OUT = Path("/tmp/landfall-verify")
OUT.mkdir(parents=True, exist_ok=True)


def text(page, selector: str) -> str:
    return page.locator(selector).inner_text()


def main() -> None:
    with sync_playwright() as p:
        browser = p.chromium.launch(headless=True)
        page = browser.new_page(viewport={"width": 1280, "height": 900})
        page.goto(URL, wait_until="networkidle")
        page.wait_for_timeout(800)

        body = page.inner_text("body")
        assert "awaiting chain" not in body.lower(), body[:1500]
        assert "REPLAY" in body
        assert "INTERCEPT" in body
        assert "archived receipts" in body
        # Sign flip is the artefact judges see on first paint.
        assert "−" in body or "-" in body
        assert "WETH" in body
        assert "USDC" in body
        page.screenshot(path=str(OUT / "01-cold-load.png"), full_page=True)

        # Space restages. User-out should blank then refill.
        page.keyboard.press(" ")
        page.wait_for_timeout(500)
        playing = page.inner_text("body")
        assert "Playing" in playing or "Play the race" in playing
        page.screenshot(path=str(OUT / "02-play-start.png"), full_page=True)

        page.wait_for_timeout(7000)
        done = page.inner_text("body")
        assert "INTERCEPT" in done
        assert "WETH" in done
        page.screenshot(path=str(OUT / "03-play-done.png"), full_page=True)

        # Skip to result is idempotent.
        page.keyboard.press("r")
        page.wait_for_timeout(400)
        skipped = page.inner_text("body")
        assert "INTERCEPT" in skipped

        # Sections.
        for key, heading in [("2", "Flight Tracker"), ("3", "Mechanism Inspector"), ("4", "Reserve & Receipts")]:
            page.keyboard.press(key)
            page.wait_for_timeout(400)
            assert heading in page.inner_text("body"), heading
        page.screenshot(path=str(OUT / "04-receipts.png"), full_page=True)

        # Help overlay.
        page.keyboard.press("?")
        page.wait_for_timeout(300)
        assert "play the recorded race" in page.inner_text("body").lower()
        page.keyboard.press("Escape")

        # Mobile.
        page.set_viewport_size({"width": 375, "height": 812})
        page.goto(URL, wait_until="networkidle")
        page.wait_for_timeout(800)
        mobile = page.inner_text("body")
        assert "INTERCEPT" in mobile
        assert "awaiting chain" not in mobile.lower()
        page.screenshot(path=str(OUT / "05-mobile.png"), full_page=True)

        # Buttons, not just keys.
        page.set_viewport_size({"width": 1280, "height": 900})
        page.goto(URL, wait_until="networkidle")
        page.wait_for_timeout(600)
        page.get_by_role("button", name="Play the race").click()
        page.wait_for_timeout(1500)
        page.screenshot(path=str(OUT / "06-button-play.png"), full_page=True)
        page.get_by_role("button", name="Skip to result").click()
        page.wait_for_timeout(400)
        assert "INTERCEPT" in page.inner_text("body")
        page.screenshot(path=str(OUT / "07-skip.png"), full_page=True)

        browser.close()
        print("OK")


if __name__ == "__main__":
    main()
