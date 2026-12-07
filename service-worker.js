self.addEventListener("push", event => {
  let payload = {};
  try { payload = event.data ? event.data.json() : {}; } catch (_) {}
  const title = payload.title || "Escala Videografismo";
  const options = {
    body: payload.body || "Você tem uma nova notificação.",
    icon: "./icon-192.png",
    badge: "./icon-192.png",
    tag: payload.tag || "escala-notification",
    renotify: false,
    data: { url: payload.url || "./?tab=notificacoes", detail: payload.data || {} }
  };
  event.waitUntil(self.registration.showNotification(title, options));
});
self.addEventListener("notificationclick", event => {
  event.notification.close();
  const target = new URL(event.notification.data?.url || "./?tab=notificacoes", self.registration.scope).href;
  event.waitUntil((async () => {
    const windows = await clients.matchAll({ type: "window", includeUncontrolled: true });
    for (const client of windows) {
      if ("focus" in client) {
        await client.focus();
        if ("navigate" in client) await client.navigate(target);
        return;
      }
    }
    if (clients.openWindow) await clients.openWindow(target);
  })());
});
self.addEventListener("pushsubscriptionchange", event => {
  event.waitUntil((async () => {
    try {
      const reg = await self.registration;
      const sub = await reg.pushManager.getSubscription();
      if (sub) return;
      // A subscription is recreated when the user opens the app and re-enables push.
    } catch (_) {}
  })());
});
