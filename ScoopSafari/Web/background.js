// Only this script may talk to the app, so it passes the page's messages on to
// SafariWebExtensionHandler.swift. Safari ignores the application ID.
const FOR_APP = ["save", "cancel", "look-up", "sizes"];

browser.runtime.onMessage.addListener((message, sender, reply) => {
  if (!FOR_APP.includes(message?.type)) return false;
  browser.runtime.sendNativeMessage("scoop", message).then(
    (answer) => reply(answer),
    (error) => reply({ code: "no-app", error: `Scoop's app part didn't answer. ${error?.message || ""}`.trim() }),
  );
  return true;  // the reply comes later
});
