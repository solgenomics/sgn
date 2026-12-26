// The numbered steps of the page: only one <section class="ta-step"> is shown.
export function createSteps({ qs, qsa, canShow, onShow }) {
  let current = 1;

  function showStep(step) {
    if (!canShow(+step)) return false;
    current = +step;
    qsa(".ta-step").forEach((section) => {
      section.style.display = +section.dataset.step === current ? "" : "none";
    });
    qsa("#ta-stepper li").forEach((item) => {
      item.classList.toggle("active", +item.dataset.step === current);
      item.classList.toggle("done", +item.dataset.step < current);
    });
    onShow(current);
    return true;
  }

  function initSteps() {
    qsa("#ta-stepper li").forEach((item) => {
      item.addEventListener("click", () => showStep(item.dataset.step));
    });
    qsa("#trial-allocation-page [data-goto]").forEach((button) => {
      button.addEventListener("click", () => {
        if (showStep(button.dataset.goto)) {
          qs("#ta-stepper")?.scrollIntoView({ block: "center" });
        }
      });
    });
  }

  return { initSteps, showStep, currentStep: () => current };
}
