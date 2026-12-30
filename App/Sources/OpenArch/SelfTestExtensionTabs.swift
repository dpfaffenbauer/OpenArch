import AppKit
import OpenArchCore

/// Tabs an extension opens with chrome.tabs.create (issue #82): OpenArch
/// shows the very tab Chrome made, so the extension reaches its page by the
/// id it got and can close it; it opens in a space with the extension's
/// profile, and in the background when the extension asks for that.
/// `--selftest --extension-tabs-test` runs only these.
extension SelfTest {
    func extensionTabsTest(then done: @escaping () -> Void) {
        guard let home = library.spaces.first, let other = library.spaces.last, other.profileID != home.profileID else {
            expect(false, "two spaces with profiles of their own")
            return done()
        }
        browser.switchSpace(to: home)
        let source = browser.openInNewTab("https://example.com/opener")
        let front = "https://example.org/?extension-front"
        let behind = "https://example.org/?extension-behind"
        let elsewhere = "https://example.org/?extension-other-profile"

        func ask(_ item: Item, _ check: String, _ url: String, active: Bool = true) {
            item.pane?.executeJavaScript("postMessage({openarchProbe: '\(check)', url: '\(url)', active: \(active)}, '*')")
        }
        func answer(_ check: String, _ url: String) -> String? {
            let start = "\(check) \(url) "
            return extensionTabChecks.last { $0.hasPrefix(start) }.map { String($0.dropFirst(start.count)) }
        }
        func tabs(_ url: String, in space: Space) -> [Item] { space.today.allTabs.filter { $0.currentURL == url } }

        /// The extension opens |url| from |item|'s page and talks to the tab.
        func open(_ url: String, from item: Item, active: Bool, _ next: @escaping (String) -> Void) {
            ask(item, "create", url, active: active)
            eventually({ answer("create", url) != nil }, timeout: 12) { _ in next(answer("create", url) ?? "none") }
        }

        eventually({ source.liveTitle == "Example Domain" && !source.isLoading }, timeout: 15) { ready in
            self.expect(ready, "a page for the extension (\(source.displayTitle))")
            // The content script listens once the document is idle.
            after(1) {
                open(front, from: source, active: true) { reply in
                    let opened = tabs(front, in: home)
                    self.expect(reply == "answered", "an extension reaches the tab it opened by its id (\(reply))")
                    self.expect(opened.count == 1 && self.browser.state.activeItem === opened.first
                                && opened.first?.pane?.isVisible == true,
                                "the tab shows once in the sidebar, in front (\(opened.count))")
                    open(behind, from: source, active: false) { reply in
                        let hidden = tabs(behind, in: home)
                        self.expect(reply == "answered" && hidden.count == 1 && hidden.first?.pane?.isVisible == false
                                    && self.browser.state.activeItem === opened.first,
                                    "one it opens in the background loads there (\(reply), \(hidden.count))")
                        // The probe runs in one profile only: a page as the
                        // engine hands over another profile's.
                        let page = OACPane(profile: self.library.profile(id: other.profileID).chromium, url: elsewhere)
                        OACPane.externalPageHandler?(page, elsewhere, false)
                        page.load()
                        let own = tabs(elsewhere, in: other)
                        self.expect(own.count == 1 && own.first?.pane === page && tabs(elsewhere, in: home).isEmpty,
                                    "a tab of another profile goes to a space with that profile (\(own.count))")
                        self.expect(self.browser.state.space === home && self.browser.state.activeItem === opened.first
                                    && !own.isEmpty && other.activeItemID == own.first?.id,
                                    "the space stays, and the tab waits in the other one")
                        self.eventually({ own.first?.liveTitle == "Example Domain" }, timeout: 8) { loaded in
                            self.expect(loaded, "it loads there")
                            ask(source, "remove", front)
                            self.eventually({ tabs(front, in: home).isEmpty }) { closed in
                                self.expect(closed, "the extension closes its tab, and the sidebar's goes too (\(answer("remove", front) ?? "none"))")
                                for tab in hidden + own + [source] { self.browser.close(tab) }
                                done()
                            }
                        }
                    }
                }
            }
        }
    }
}
