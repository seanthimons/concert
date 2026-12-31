// Dedicated local benchmark page. Measure the installed review widget only.
(() => {
  const id = "review-curation_table";
  const results = { first: null, pages: [] };
  const received = () => performance.now();
  const body = () => document.querySelector("#" + id + " .rt-tbody");
  function paint(start, previous, save) {
    function frame() {
      const table = body();
      const rows = table && table.querySelectorAll(".rt-tr");
      if (!rows || rows.length !== 25 || rows[0].textContent === previous) {
        if (received() - start < 30000) requestAnimationFrame(frame);
        else save({ error: "No change to the 25-row page" });
        return;
      }
      const added = received();
      requestAnimationFrame(() => {
        save({ rows: rows.length, dom_ms: added - start, frame_ms: received() - start });
      });
    }
    requestAnimationFrame(frame);
  }
  $(document).on("shiny:value", event => {
    if (event.name === id && event.value && !results.first) {
      const start = received();
      results.delivery_ms = start;
      paint(start, null, timing => { results.first = timing; });
    }
  });
  window.sessionBenchmark = {
    results,
    async pages() {
      for (const page of [1, 10, 39, 2, 0]) {
        const previous = body().querySelector(".rt-tr").textContent;
        const timing = await new Promise(resolve => {
          const start = received();
          Reactable.gotoPage(id, page);
          paint(start, previous, resolve);
        });
        results.pages.push({ page, ...timing });
        if (timing.error) break;
      }
      return results;
    },
    probe(bytes) {
      const transfer = new DataTransfer();
      transfer.items.add(new File([new Uint8Array(bytes)], "synthetic.csv", { type: "text/csv" }));
      const upload = document.getElementById("upload");
      upload.files = transfer.files;
      upload.dispatchEvent(new Event("change", { bubbles: true }));
    }
  };
})();
