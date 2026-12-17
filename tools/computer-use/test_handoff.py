from dataclasses import dataclass, replace
from time import monotonic
import unittest
from uuid import uuid4

from playwright.sync_api import sync_playwright

from fixtures import launch_browser


@dataclass(frozen=True)
class Turn:
    session: str
    epoch: int
    controller: str
    document: str


class Handoff:
    def __init__(self, page, paired, account, clock=monotonic):
        self.page = page
        self.paired = paired
        self.account = account
        self.clock = clock
        self.expires = clock() + 60
        self.current = Turn(uuid4().hex, 0, "agent", self.document())

    def document(self):
        return self.page.evaluate("JSON.stringify([location.origin, performance.timeOrigin, document.body.dataset.revision])")

    def check(self, turn, actor):
        if self.clock() >= self.expires:
            self.cancel()
        if turn != self.current or actor != turn.controller or actor not in ("agent", self.paired):
            raise PermissionError
        if turn.document != self.document():
            self.move("paused")
            raise PermissionError

    def move(self, owner):
        self.current = replace(self.current, controller=owner, epoch=self.current.epoch + 1,
                               document=self.document())
        return self.current

    def pause(self, turn):
        self.check(turn, "agent")
        self.move("paused")

    def takeover(self, peer, expected):
        if (peer != self.paired or self.current != expected
                or self.current.controller not in ("agent", "paused") or self.clock() >= self.expires):
            raise PermissionError
        return self.move(peer)

    def frame(self, turn, peer):
        self.check(turn, peer)
        if peer != self.paired:
            raise PermissionError
        frame = self.page.screenshot()
        self.check(turn, peer)
        return frame

    def resume(self, turn, peer):
        self.check(turn, peer)
        if peer != self.paired or self.page.locator("main").get_attribute("data-account") != self.account:
            raise PermissionError
        self.check(turn, peer)
        return self.move("agent")

    def disconnect(self):
        if self.current.controller != "cancelled":
            self.move("paused")

    def cancel(self):
        self.current = replace(self.current, epoch=self.current.epoch + 1, controller="cancelled")


class BrowserHandoff(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        api = sync_playwright().start()
        cls.addClassCleanup(api.stop)
        cls.browser = launch_browser(api)
        cls.addClassCleanup(cls.browser.close)

    def setUp(self):
        self.context = self.browser.new_context(offline=True)
        self.addCleanup(self.context.close)
        self.page = self.context.new_page()
        self.page.set_content('<body data-revision="1"><main data-account="work">Review needed</main></body>')
        self.time = 0
        self.host = Handoff(self.page, "phone", "work", lambda: self.time)
        self.original = self.host.current

    def take(self):
        return self.host.takeover("phone", self.host.current)

    def test_assistance_preserves_page_and_invalidates_both_old_controllers(self):
        self.host.pause(self.original)
        owner = self.take()
        with self.assertRaises(PermissionError):
            self.host.check(self.original, "agent")
        frame = self.host.frame(owner, "phone")
        self.page.locator("main").evaluate("el => el.textContent = 'Review complete'")
        self.assertNotEqual(frame, self.host.frame(owner, "phone"))
        resumed = self.host.resume(owner, "phone")
        self.host.check(resumed, "agent")
        self.assertEqual(self.page.locator("main").inner_text(), "Review complete")
        self.assertEqual(len(self.context.pages), 1)
        with self.assertRaises(PermissionError):
            self.host.frame(owner, "phone")
        with self.assertRaises(PermissionError):
            self.host.check(self.original, "agent")

    def test_wrong_peer_replay_and_simultaneous_control(self):
        with self.assertRaises(PermissionError):
            self.host.takeover("other", self.original)
        with self.assertRaises(PermissionError):
            self.host.takeover("phone", replace(self.original, session="other"))
        owner = self.take()
        with self.assertRaises(PermissionError):
            self.take()
        with self.assertRaises(PermissionError):
            self.host.frame(owner, "other")
        self.host.disconnect()
        with self.assertRaises(PermissionError):
            self.host.takeover("phone", self.original)
        with self.assertRaises(PermissionError):
            self.host.resume(owner, "phone")
        self.assertEqual(self.host.current.controller, "paused")
        self.host.resume(self.take(), "phone")

    def test_changed_account_or_document_blocks_resume(self):
        owner = self.take()
        self.page.locator("main").evaluate("el => el.dataset.account = 'other'")
        with self.assertRaises(PermissionError):
            self.host.resume(owner, "phone")
        self.page.evaluate("document.body.dataset.revision = '2'")
        with self.assertRaises(PermissionError):
            self.host.frame(owner, "phone")
        self.assertEqual(self.host.current.controller, "paused")

    def test_expiry_and_cancellation_are_terminal(self):
        owner = self.take()
        self.time = 60
        with self.assertRaises(PermissionError):
            self.host.resume(owner, "phone")
        self.host.disconnect()
        self.assertEqual(self.host.current.controller, "cancelled")
        self.time = 0
        with self.assertRaises(PermissionError):
            self.take()

    def test_cancel_while_agent_is_running(self):
        self.host.cancel()
        with self.assertRaises(PermissionError):
            self.host.check(self.original, "agent")
        with self.assertRaises(PermissionError):
            self.take()
