(() => {
    "use strict";

    const query = (attribute, key) => document.querySelector(`[${attribute}="${key}"]`);

    async function load(button, key) {
        const status = query("data-prompt-detail", key)?.querySelector("[data-prompt-status]");
        const text = query("data-prompt-text", key);
        const copy = query("data-prompt-copy", key);
        if (!status || !text || !copy) {
            return;
        }

        try {
            const response = await fetch(button.dataset.promptUrl, { headers: { Accept: "application/json" } });
            const body = await response.json();
            if (!response.ok) {
                status.textContent = body.error || "The prompt could not be rebuilt.";
                return;
            }

            text.textContent = body.prompt;
            text.hidden = false;
            copy.hidden = false;
            status.hidden = true;
            button.dataset.promptLoaded = "true";
        } catch {
            status.textContent = "The prompt could not be rebuilt.";
        }
    }

    document.addEventListener("DOMContentLoaded", () => {
        document.querySelectorAll("[data-prompt-toggle]").forEach(button => {
            button.addEventListener("click", () => {
                const key = button.dataset.promptToggle;
                const row = query("data-prompt-detail", key);
                if (!row) {
                    return;
                }

                const expanded = row.hidden;
                row.hidden = !expanded;
                button.setAttribute("aria-expanded", expanded ? "true" : "false");
                button.setAttribute("aria-label", expanded ? "Hide prompt" : "Show prompt");
                button.textContent = expanded ? "\u2212" : "+";
                if (expanded && button.dataset.promptLoaded !== "true") {
                    load(button, key);
                }
            });
        });

        document.querySelectorAll("[data-prompt-copy]").forEach(button => {
            button.addEventListener("click", async () => {
                const text = query("data-prompt-text", button.dataset.promptCopy);
                if (text && navigator.clipboard) {
                    await navigator.clipboard.writeText(text.textContent);
                    button.textContent = "Copied";
                    setTimeout(() => { button.textContent = "Copy prompt"; }, 1500);
                }
            });
        });
    });
})();
