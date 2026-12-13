const show = document.getElementById("show");
const hold = document.getElementById("hold");

async function start() {
  const [tab] = await browser.tabs.query({ active: true, currentWindow: true });
  let site = "";
  try {
    const url = new URL(tab.url);
    if (/^https?:$/.test(url.protocol)) site = url.hostname.replace(/^www\./, "");
  } catch (error) { /* a blank or built-in page */ }

  if (!site) {
    show.disabled = true;
    hold.disabled = true;
    document.getElementById("note").hidden = false;
    return;
  }

  document.getElementById("site").textContent = `on ${site}`;
  const { offSites = [] } = await browser.storage.local.get("offSites");
  hold.checked = !offSites.includes(site);

  hold.onchange = async () => {
    const { offSites: current = [] } = await browser.storage.local.get("offSites");
    const others = current.filter((name) => name !== site);
    await browser.storage.local.set({ offSites: hold.checked ? others : [...others, site] });
  };

  show.onclick = async () => {
    try {
      await browser.tabs.sendMessage(tab.id, { type: "show-page" });
      window.close();
    } catch (error) {
      document.getElementById("note").hidden = false;
    }
  };
}

start();
