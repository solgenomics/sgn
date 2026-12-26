import { TIMES } from "./symbols.js";

// Short messages in the corner of the page. Errors stay until they are closed.
export function notify(message, type = "warning") {
  let box = document.getElementById("ta-toasts");
  if (!box) {
    box = document.createElement("div");
    box.id = "ta-toasts";
    box.setAttribute("aria-live", "polite");
    document.body.appendChild(box);
  }

  // the same message is not shown twice
  Array.from(box.children)
    .filter((toast) => toast.dataset.message === String(message))
    .forEach((toast) => toast.remove());

  const toast = document.createElement("div");
  toast.className = `ta-toast ta-toast-${type}`;
  toast.dataset.message = message;
  const text = document.createElement("span");
  text.textContent = message;
  const close = document.createElement("button");
  close.type = "button";
  close.className = "close";
  close.setAttribute("aria-label", "Close");
  close.textContent = TIMES;
  close.addEventListener("click", () => toast.remove());
  toast.append(text, close);
  box.appendChild(toast);

  if (type !== "error") {
    setTimeout(() => toast.remove(), 4000 + String(message).length * 40);
  }
}
