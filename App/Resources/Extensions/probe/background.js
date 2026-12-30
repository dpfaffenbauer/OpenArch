console.log('[probe] service worker started');

// Each check is its own message so a hanging API can't hide the others.
const checks = {
  ping: async () => 'pong',
  storage: async () => {
    await chrome.storage.local.set({ lastPing: Date.now() });
    const { lastPing } = await chrome.storage.local.get('lastPing');
    return typeof lastPing === 'number' ? 'ok' : 'missing';
  },
  tabs: async () => (await chrome.tabs.query({})).length + ' tab(s)',
  sender: async (sender) => 'tab id ' + (sender.tab?.id ?? 'none'),
  // Whether the asking page is its window's active tab, as an extension
  // that acts on "the current tab" (a password manager) finds it.
  active: async (sender) => {
    const [tab] = await chrome.tabs.query({ active: true, windowId: sender.tab?.windowId });
    return tab && tab.id === sender.tab?.id ? 'self' : 'other (' + (tab?.url ?? 'none') + ')';
  },
  // Opens a tab and talks to its page by the id it got, as a password
  // manager's sign-in does (issue #82).
  create: async (sender, { url, active }) => {
    const { id } = await chrome.tabs.create({ url, active });
    created.set(url, id);
    let failure = 'no answer';
    for (let i = 0; i < 32; i++) {
      await new Promise((resolve) => setTimeout(resolve, 250));
      try {
        const reply = await chrome.tabs.sendMessage(id, 'openarch-probe-where');
        return reply === url ? 'answered' : 'answered as ' + reply;
      } catch (error) {
        failure = error.message;
      }
    }
    return 'lost (' + failure + ')';
  },
  remove: async (sender, { url }) => {
    await chrome.tabs.remove(created.get(url));
    return 'removed';
  },
};
const created = new Map();

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  const check = checks[message?.check];
  if (!check) {
    return false;
  }
  check(sender, message)
    .then((result) => sendResponse({ result }))
    .catch((error) => sendResponse({ error: error.message }));
  return true;
});
