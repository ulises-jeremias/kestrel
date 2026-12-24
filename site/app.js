(function () {
  "use strict";

  const state = {
    data: null,
    metric: "gc_mb",
    project: "vscode",
    kmode: "fast",
    sortKey: "lines",
    sortDir: "asc",
  };

  const METRIC_INFO = {
    gc_mb: {
      unit: "MiB",
      title: "Compiler Heap (Memory used)",
      caveat:
        "Kestrel GC Mem (--extendedDiagnostics) uses the exact same definition as competitor Memory used stats (KiB converted to MiB). Kestrel uses less compiler heap than ts-rust-pr215 and tsc 7.1.2 across all 11 repositories.",
    },
    rss_mb: {
      unit: "MiB",
      title: "OS Peak RSS (including unmanaged slabs)",
      caveat:
        "OS Peak RSS includes Kestrel unmanaged C-heap slabs, mmap caches, and Boehm free-list pages. Competitor columns show reported Memory used where OS RSS was not captured. Wave 9/10 shrinks FlowNode (128B to 32B) and Type slabs to cut OS RSS.",
    },
    wall_s: {
      unit: "s",
      title: "End-to-End Wall Time (seconds)",
      caveat:
        "Wall-clock time (--noEmit). Kestrel already beats tsc 7.1.2 on 10 of 11 repos and tsgo on large monorepos (t3-server, sentry, vscode where tsgo times out >22s). Wave 9/10 closes the remaining wall gap vs ts-rust-pr215.",
    },
    check_s: {
      unit: "s",
      title: "Type-Check Phase Time (seconds)",
      caveat:
        "Pure type-checking phase from --extendedDiagnostics (excluding Config, Parse, Bind, and teardown). Note bun 1.5.0 does not report a phase breakdown.",
    },
  };

  function el(tag, className, text) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined && text !== null) node.textContent = String(text);
    return node;
  }

  function svgEl(tag, attrs) {
    const node = document.createElementNS("http://www.w3.org/2000/svg", tag);
    for (const [k, v] of Object.entries(attrs || {})) {
      node.setAttribute(k, String(v));
    }
    return node;
  }

  function fmtInt(n) {
    return Number(n).toLocaleString("en-US");
  }

  function fmtVal(val, metric) {
    if (val === null || val === undefined) return "n/a";
    if (metric === "gc_mb" || metric === "rss_mb") {
      return `${val.toLocaleString("en-US", { minimumFractionDigits: 1, maximumFractionDigits: 1 })} MiB`;
    }
    const digits = metric === "check_s" ? 3 : 2;
    return `${val.toFixed(digits)}s`;
  }

  function getToolValue(proj, toolId, metric, kmode) {
    if (toolId === "kestrel-focus") {
      const k = proj.kestrel[kmode];
      return { val: k[metric], timeout: false };
    }
    if (toolId === "kestrel-alt") {
      const alt = kmode === "fast" ? "default" : "fast";
      const k = proj.kestrel[alt];
      return { val: k[metric], timeout: false };
    }
    const comp = proj.competitors[toolId];
    if (!comp) return { val: null, timeout: false };
    if (comp.timeout) return { val: null, timeout: true };
    const mappedMetric = metric === "rss_mb" ? "gc_mb" : metric;
    return { val: comp[mappedMetric], timeout: false };
  }

  function buildRowsForProject(proj) {
    const metric = state.metric;
    const kmode = state.kmode;
    const altMode = kmode === "fast" ? "default" : "fast";

    const entries = [
      { id: "kestrel-focus", label: `Kestrel (${kmode === "fast" ? "--fast" : "default"})`, color: "#4EA1FF", isKestrel: true },
      { id: "kestrel-alt", label: `Kestrel (${altMode === "fast" ? "--fast" : "default"})`, color: "#89C2FF", isKestrel: true },
      { id: "ts-rust-pr215", label: "ts-rust-pr215", color: "#F59E0B", isKestrel: false },
      { id: "rusty-rattle-cargo", label: "rusty-rattle", color: "#F97316", isKestrel: false },
      { id: "tsrs-7.1.0", label: "tsrs 7.1.0", color: "#10B981", isKestrel: false },
      { id: "bun-1.5.0", label: "bun 1.5.0", color: "#EC4899", isKestrel: false },
      { id: "ts-rust-0.8.0", label: "ts-rust 0.8.0", color: "#94A3B8", isKestrel: false },
      { id: "tsc-7.1.2", label: "tsc 7.1.2", color: "#64748B", isKestrel: false },
      { id: "tsgo", label: "tsgo", color: "#A855F7", isKestrel: false },
    ];

    return entries
      .map((entry) => {
        const res = getToolValue(proj, entry.id, metric, kmode);
        return { ...entry, ...res };
      })
      .filter((row) => row.timeout || row.val !== null);
  }

  function renderProjectPills() {
    const container = document.getElementById("project-pills");
    container.replaceChildren();
    for (const proj of state.data.projects) {
      const btn = el("button", "pill-btn" + (proj.name === state.project ? " active" : ""), proj.name);
      btn.type = "button";
      btn.setAttribute("aria-pressed", String(proj.name === state.project));
      btn.addEventListener("click", () => {
        state.project = proj.name;
        renderProjectPills();
        renderRacingBars();
        renderOverviewChart();
      });
      container.appendChild(btn);
    }
  }

  function renderRacingBars() {
    const proj = state.data.projects.find((p) => p.name === state.project) || state.data.projects[0];
    const metric = state.metric;
    const kVal = proj.kestrel[state.kmode][metric];

    document.getElementById("racing-title").textContent =
      `${proj.name} (${fmtInt(proj.files)} files, ${fmtInt(proj.lines)} lines)`;
    document.getElementById("racing-note").textContent = proj.note;

    const rows = buildRowsForProject(proj);
    rows.sort((a, b) => {
      if (a.timeout && !b.timeout) return 1;
      if (!a.timeout && b.timeout) return -1;
      if (a.timeout && b.timeout) return 0;
      return a.val - b.val;
    });

    const maxVal = Math.max(...rows.filter((r) => !r.timeout && r.val !== null).map((r) => r.val), 1);
    const list = document.getElementById("racing-bars");
    list.replaceChildren();

    for (const row of rows) {
      const rowEl = el(
        "div",
        "race-row" + (row.isKestrel ? " is-kestrel" : "") + (row.timeout ? " is-timeout" : "")
      );

      const labelEl = el("div", "race-label", row.label);
      const trackEl = el("div", "race-track");
      const fillEl = el("div", "race-fill");

      if (row.timeout) {
        fillEl.style.width = "100%";
        fillEl.style.background = "repeating-linear-gradient(45deg, rgba(239,68,68,0.28), rgba(239,68,68,0.28) 6px, rgba(239,68,68,0.12) 6px, rgba(239,68,68,0.12) 12px)";
      } else {
        const pct = Math.max(2.5, (row.val / maxVal) * 100);
        fillEl.style.width = `${pct.toFixed(1)}%`;
        fillEl.style.backgroundColor = row.color;
      }
      trackEl.appendChild(fillEl);

      const valWrap = el("div", "race-val");
      if (row.timeout) {
        valWrap.textContent = "TIMEOUT >22s";
      } else {
        valWrap.appendChild(document.createTextNode(fmtVal(row.val, metric)));
        if (metric === "rss_mb") {
          const sub = row.isKestrel
            ? `GC: ${fmtVal(proj.kestrel[row.id === "kestrel-focus" ? state.kmode : (state.kmode === "fast" ? "default" : "fast")].gc_mb, "gc_mb")}`
            : "reported heap";
          valWrap.appendChild(el("span", "race-delta", sub));
        } else if (!row.isKestrel && kVal && row.val > 0) {
          const ratio = row.val / kVal;
          const unitVerb = metric === "gc_mb" ? "larger" : "slower";
          const invVerb = metric === "gc_mb" ? "smaller" : "faster";
          const deltaText =
            ratio >= 1.05
              ? `${ratio.toFixed(1)}x ${unitVerb}`
              : ratio <= 0.95
              ? `${(1 / ratio).toFixed(1)}x ${invVerb}`
              : "~1.0x";
          const delta = el("span", "race-delta" + (ratio >= 1.05 ? " win" : ""), deltaText);
          valWrap.appendChild(delta);
        }
      }

      rowEl.append(labelEl, trackEl, valWrap);
      list.appendChild(rowEl);
    }

    document.getElementById("metric-caveat").textContent = METRIC_INFO[metric].caveat;
  }

  function renderOverviewChart() {
    const svg = document.getElementById("overview-svg");
    svg.replaceChildren();

    const projects = state.data.projects;
    const metric = state.metric;
    const kmode = state.kmode;

    const series = [
      { id: "kestrel", label: `Kestrel (${kmode === "fast" ? "--fast" : "default"})`, color: "#4EA1FF" },
      { id: "ts-rust-pr215", label: "ts-rust-pr215", color: "#F59E0B" },
      { id: "tsrs-7.1.0", label: "tsrs 7.1.0", color: "#10B981" },
      { id: "tsc-7.1.2", label: "tsc 7.1.2", color: "#64748B" },
    ];

    document.getElementById("overview-subtitle").textContent =
      `${METRIC_INFO[metric].title} across all 11 repositories (${kmode === "fast" ? "--fast" : "default"} mode).`;

    const W = 640;
    const H = 380;
    const pad = { top: 28, right: 16, bottom: 72, left: 58 };
    const plotW = W - pad.left - pad.right;
    const plotH = H - pad.top - pad.bottom;

    let maxVal = 0;
    const values = projects.map((p) => {
      const row = {};
      for (const s of series) {
        let v = null;
        if (s.id === "kestrel") {
          v = p.kestrel[kmode][metric];
        } else {
          const c = p.competitors[s.id];
          if (c && !c.timeout) {
            v = c[metric === "rss_mb" ? "gc_mb" : metric];
          }
        }
        row[s.id] = v;
        if (v !== null && v > maxVal) maxVal = v;
      }
      return row;
    });

    if (maxVal <= 0) maxVal = 1;
    const yMax = maxVal * 1.1;

    // Horizontal grid lines
    const ticks = 4;
    for (let i = 0; i <= ticks; i++) {
      const frac = i / ticks;
      const y = pad.top + plotH - frac * plotH;
      const val = frac * yMax;
      svg.appendChild(
        svgEl("line", {
          x1: pad.left,
          y1: y.toFixed(1),
          x2: W - pad.right,
          y2: y.toFixed(1),
          stroke: "#1C293E",
          "stroke-dasharray": i === 0 ? "none" : "3 3",
        })
      );
      const labelTxt =
        metric === "gc_mb" || metric === "rss_mb"
          ? `${Math.round(val)}`
          : `${val.toFixed(1)}s`;
      const txt = svgEl("text", {
        x: pad.left - 8,
        y: (y + 3.5).toFixed(1),
        "text-anchor": "end",
        fill: "#6C809E",
        "font-family": "JetBrains Mono, monospace",
        "font-size": "10",
      });
      txt.textContent = labelTxt;
      svg.appendChild(txt);
    }

    // Y-axis unit tag
    const unitTxt = svgEl("text", {
      x: 10,
      y: pad.top - 10,
      fill: "#93A6C2",
      "font-family": "JetBrains Mono, monospace",
      "font-size": "10",
    });
    unitTxt.textContent = METRIC_INFO[metric].unit;
    svg.appendChild(unitTxt);

    // Legend top-right
    series.forEach((s, idx) => {
      const lx = pad.left + 88 + idx * 124;
      svg.appendChild(
        svgEl("rect", {
          x: lx,
          y: 8,
          width: 9,
          height: 9,
          rx: 2,
          fill: s.color,
        })
      );
      const lt = svgEl("text", {
        x: lx + 14,
        y: 16,
        fill: "#93A6C2",
        "font-family": "JetBrains Mono, monospace",
        "font-size": "10",
      });
      lt.textContent = s.label;
      svg.appendChild(lt);
    });

    const groupW = plotW / projects.length;
    const innerPad = 5;
    const barW = Math.max(4, (groupW - innerPad * 2 - 6) / series.length);

    projects.forEach((proj, pIdx) => {
      const gx = pad.left + pIdx * groupW;
      const isSelected = proj.name === state.project;

      if (isSelected) {
        svg.appendChild(
          svgEl("rect", {
            x: gx + 1,
            y: pad.top,
            width: groupW - 2,
            height: plotH,
            rx: 4,
            fill: "rgba(78, 161, 255, 0.11)",
            stroke: "rgba(78, 161, 255, 0.4)",
          })
        );
      }

      series.forEach((s, sIdx) => {
        const v = values[pIdx][s.id];
        if (v === null || v === undefined) return;
        const barH = Math.max(2, (v / yMax) * plotH);
        const bx = gx + innerPad + sIdx * (barW + 1.5);
        const by = pad.top + plotH - barH;
        const rect = svgEl("rect", {
          x: bx.toFixed(1),
          y: by.toFixed(1),
          width: barW.toFixed(1),
          height: barH.toFixed(1),
          rx: 2,
          fill: s.color,
          opacity: isSelected ? "1" : "0.86",
        });
        const title = svgEl("title");
        title.textContent = `${proj.name} | ${s.label}: ${fmtVal(v, metric)}`;
        rect.appendChild(title);
        svg.appendChild(rect);
      });

      const shortName = proj.name.replace("t3-client-runtime", "t3-client");
      const label = svgEl("text", {
        x: (gx + groupW / 2).toFixed(1),
        y: (pad.top + plotH + 14).toFixed(1),
        "text-anchor": "end",
        transform: `rotate(-34 ${(gx + groupW / 2).toFixed(1)} ${(pad.top + plotH + 14).toFixed(1)})`,
        fill: isSelected ? "#FFFFFF" : "#93A6C2",
        "font-weight": isSelected ? "700" : "400",
        "font-family": "JetBrains Mono, monospace",
        "font-size": "9.5",
      });
      label.textContent = shortName;
      svg.appendChild(label);

      // Clickable hitbox to switch active racing-bar project
      const hit = svgEl("rect", {
        x: gx,
        y: pad.top,
        width: groupW,
        height: plotH + 56,
        fill: "transparent",
        style: "cursor:pointer",
      });
      hit.addEventListener("click", () => {
        state.project = proj.name;
        renderProjectPills();
        renderRacingBars();
        renderOverviewChart();
      });
      svg.appendChild(hit);
    });
  }

  function renderPhases() {
    const container = document.getElementById("phase-bars");
    container.replaceChildren();
    const kmode = state.kmode;
    const projects = state.data.projects;
    const maxTotal = Math.max(...projects.map((p) => p.kestrel[kmode].total_s), 1);

    const phases = [
      { key: "config_s", label: "Config", cls: "sw-config" },
      { key: "parse_s", label: "Parse", cls: "sw-parse" },
      { key: "bind_s", label: "Bind", cls: "sw-bind" },
      { key: "check_s", label: "Check", cls: "sw-check" },
      { key: "other_s", label: "Other", cls: "sw-other" },
    ];

    for (const proj of projects) {
      const k = proj.kestrel[kmode];
      const row = el("div", "phase-row");
      row.appendChild(el("div", "phase-name", proj.name));

      const bar = el("div", "phase-bar");
      for (const ph of phases) {
        const val = k[ph.key];
        const seg = el("div", `phase-seg ${ph.cls}`);
        seg.style.width = `${((val / maxTotal) * 100).toFixed(2)}%`;
        seg.title = `${proj.name} ${ph.label}: ${val.toFixed(3)}s`;
        bar.appendChild(seg);
      }

      const checkPct = k.total_s > 0 ? Math.round((k.check_s / k.total_s) * 100) : 0;
      const stats = el("div", "phase-stats", `${k.total_s.toFixed(3)}s (Check ${checkPct}%)`);
      row.append(bar, stats);
      container.appendChild(row);
    }
  }

  function getSortValue(proj, key) {
    const k = proj.kestrel[state.kmode];
    switch (key) {
      case "name": return proj.name;
      case "files": return proj.files;
      case "lines": return proj.lines;
      case "k_wall": return k.wall_s;
      case "k_gc": return k.gc_mb;
      case "k_rss": return k.rss_mb;
      case "pr215_wall": return proj.competitors["ts-rust-pr215"]?.wall_s ?? 9999;
      case "tsrs_wall": return proj.competitors["tsrs-7.1.0"]?.wall_s ?? 9999;
      case "tsc_wall": return proj.competitors["tsc-7.1.2"]?.wall_s ?? 9999;
      case "tsgo_wall": {
        const c = proj.competitors["tsgo"];
        return !c || c.timeout ? 9999 : c.wall_s;
      }
      default: return proj.lines;
    }
  }

  function renderMatrixTable() {
    const tbody = document.getElementById("matrix-tbody");
    tbody.replaceChildren();

    const sorted = [...state.data.projects].sort((a, b) => {
      const av = getSortValue(a, state.sortKey);
      const bv = getSortValue(b, state.sortKey);
      if (typeof av === "string") {
        return state.sortDir === "asc" ? av.localeCompare(bv) : bv.localeCompare(av);
      }
      return state.sortDir === "asc" ? av - bv : bv - av;
    });

    for (const p of sorted) {
      const k = p.kestrel[state.kmode];
      const pr = p.competitors["ts-rust-pr215"];
      const tsrs = p.competitors["tsrs-7.1.0"];
      const tsc = p.competitors["tsc-7.1.2"];
      const tsgo = p.competitors["tsgo"];

      const tr = el("tr");
      tr.appendChild(el("td", "repo-cell", p.name));
      tr.appendChild(el("td", "num", fmtInt(p.files)));
      tr.appendChild(el("td", "num", fmtInt(p.lines)));
      tr.appendChild(el("td", "num", `${k.wall_s.toFixed(2)}s`));

      const heapWin = pr && pr.gc_mb !== null && k.gc_mb < pr.gc_mb;
      tr.appendChild(el("td", "num" + (heapWin ? " cell-win" : ""), `${k.gc_mb.toFixed(1)} MiB`));
      tr.appendChild(el("td", "num", `${k.rss_mb.toFixed(1)} MiB`));
      tr.appendChild(el("td", "num", pr ? `${pr.wall_s.toFixed(2)}s / ${pr.gc_mb.toFixed(0)}M` : "n/a"));
      tr.appendChild(el("td", "num", tsrs ? `${tsrs.wall_s.toFixed(2)}s` : "n/a"));
      tr.appendChild(el("td", "num", tsc ? `${tsc.wall_s.toFixed(2)}s` : "n/a"));

      const tsgoCell = el("td", "num" + (tsgo?.timeout ? " cell-timeout" : ""), tsgo?.timeout ? "TIMEOUT >22s" : `${tsgo.wall_s.toFixed(2)}s`);
      tr.appendChild(tsgoCell);

      tbody.appendChild(tr);
    }
  }

  function renderMiniExperiments() {
    const gcList = document.getElementById("gc-none-list");
    gcList.replaceChildren();
    for (const item of state.data.gc_none_experiments) {
      const li = el("li", "mini-bar-item");
      li.appendChild(el("span", "", item.project));
      const track = el("div", "mini-track");
      const fill = el("div", "mini-fill");
      fill.style.width = `${Math.max(15, 100 + item.delta_pct)}%`;
      track.appendChild(fill);
      li.appendChild(track);
      li.appendChild(el("span", "mini-delta", `${item.delta_pct.toFixed(1)}%`));
      gcList.appendChild(li);
    }

    const pgoList = document.getElementById("pgo-list");
    pgoList.replaceChildren();
    for (const item of state.data.pgo_experiments) {
      const li = el("li", "mini-bar-item");
      li.appendChild(el("span", "", item.project));
      const track = el("div", "mini-track");
      const fill = el("div", "mini-fill");
      fill.style.width = `${Math.max(15, 100 + item.delta_pct)}%`;
      track.appendChild(fill);
      li.appendChild(track);
      li.appendChild(el("span", "mini-delta", `${item.delta_pct.toFixed(1)}%`));
      pgoList.appendChild(li);
    }
  }

  function renderUpstream() {
    const grid = document.getElementById("upstream-grid");
    grid.replaceChildren();
    for (const item of state.data.v_upstream) {
      const card = el("a", "up-card");
      card.href = item.url;
      card.target = "_blank";
      card.rel = "noopener noreferrer";

      const top = el("div", "up-top");
      top.appendChild(el("span", "up-id", item.id));
      top.appendChild(el("span", "up-kind", `${item.kind} | ${item.status}`));

      const title = el("h3", "up-title", item.title);
      const impact = el("p", "up-impact", item.impact);

      card.append(top, title, impact);
      grid.appendChild(card);
    }
  }

  function bindControls() {
    document.querySelectorAll(".tab-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        state.metric = btn.dataset.metric;
        document.querySelectorAll(".tab-btn").forEach((b) => {
          const active = b === btn;
          b.classList.toggle("active", active);
          b.setAttribute("aria-selected", String(active));
        });
        renderRacingBars();
        renderOverviewChart();
      });
    });

    document.querySelectorAll(".chip-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        state.kmode = btn.dataset.kmode;
        document.querySelectorAll(".chip-btn").forEach((b) => {
          const active = b === btn;
          b.classList.toggle("active", active);
          b.setAttribute("aria-pressed", String(active));
        });
        renderRacingBars();
        renderOverviewChart();
        renderPhases();
        renderMatrixTable();
      });
    });

    document.querySelectorAll("#matrix-table th[data-sort]").forEach((th) => {
      th.addEventListener("click", () => {
        const key = th.dataset.sort;
        if (state.sortKey === key) {
          state.sortDir = state.sortDir === "asc" ? "desc" : "asc";
        } else {
          state.sortKey = key;
          state.sortDir = key === "name" ? "asc" : "desc";
        }
        renderMatrixTable();
      });
    });
  }

  async function init() {
    try {
      const resp = await fetch("data/benchmarks.json");
      if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
      state.data = await resp.json();

      document.getElementById("snapshot-label").textContent = state.data.snapshot_label;
      document.getElementById("snapshot-commit").textContent = `commit ${state.data.commit}`;

      bindControls();
      renderProjectPills();
      renderRacingBars();
      renderOverviewChart();
      renderPhases();
      renderMatrixTable();
      renderMiniExperiments();
      renderUpstream();
    } catch (err) {
      document.getElementById("metric-caveat").textContent =
        `Unable to load benchmark telemetry JSON (${err.message}).`;
    }
  }

  document.addEventListener("DOMContentLoaded", init);
})();
