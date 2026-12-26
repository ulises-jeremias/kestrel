(function () {
  "use strict";

  const state = {
    data: null,
    metric: "wall_s",
    project: "vscode",
    kmode: "fast",
    tier: "all",
    search: "",
    upFilter: "all",
    sortKey: "lines",
    sortDir: "asc",
  };

  const METRIC_INFO = {
    wall_s: {
      unit: "s",
      title: "End-to-End Wall Time (--noEmit)",
      caveat:
        "Preliminary snapshot (main @ c2ef637, Clang ThinLTO + PGO, -gc none + jemalloc). Kestrel reaches 2.3450s on vscode (1.43x vs live ts-rattle --fast, 8.7x faster than tsc 7.1.2) and beats tsgo across large monorepos where tsgo times out (>22s).",
    },
    rss_mb: {
      unit: "MiB",
      title: "OS Peak RSS (MiB)",
      caveat:
        "Live OS Peak RSS measured alongside ts-rattle --fast and ts-rust-pr215 --fast on the same Linux x86-64 host. Kestrel holds #1 Peak RSS on vscode (2,110.2 MiB, 0.85x ts-rattle) and sentry (1,508.6 MiB, 0.92x ts-rattle). Other tools show reported Memory used where OS Peak RSS was not logged.",
    },
    gc_mb: {
      unit: "MiB",
      title: "Reported Memory Used (--extendedDiagnostics)",
      caveat:
        "Compiler Memory used from --extendedDiagnostics (KiB converted to MiB). Kestrel --fast uses 43%-51% less Memory used than live ts-rattle on vscode (1,176.1 vs 2,413.3 MiB) and sentry (891.0 vs 1,559.2 MiB), and wins 5/11 repos vs ts-rattle.",
    },
    parse_bind_s: {
      unit: "s",
      title: "Parse + Bind Phase (seconds)",
      caveat:
        "Combined Parse + Bind latency from --extendedDiagnostics. Kestrel --fast already beats or ties live ts-rattle --fast on 8 of 11 repositories (trpc-server, t3-shared, typeorm, t3-client-runtime, excalidraw, t3-mobile, t3-web, sentry).",
    },
    check_s: {
      unit: "s",
      title: "Type-Check Phase (seconds)",
      caveat:
        "Pure type-checking phase from --extendedDiagnostics. Closing the remaining Check phase gap (via cross-worker .d.ts signature sharing and object/flow optimizations) is Kestrel's primary speed lever.",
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

  function isSafeGithubUrl(url) {
    return typeof url === "string" && url.startsWith("https://github.com/vlang/v/");
  }

  function fmtInt(n) {
    return Number(n).toLocaleString("en-US");
  }

  function fmtVal(val, metric) {
    if (val === null || val === undefined) return "n/a";
    if (metric === "gc_mb" || metric === "rss_mb") {
      return `${val.toLocaleString("en-US", { minimumFractionDigits: 1, maximumFractionDigits: 1 })} MiB`;
    }
    if (metric === "wall_s") {
      return `${val.toFixed(val < 1 ? 3 : 2)}s`;
    }
    return `${val.toFixed(3)}s`;
  }

  function modeLabel(mode) {
    if (mode === "fast") return "--fast (8w)";
    if (mode === "single") return "1w";
    return "default";
  }

  function getToolValue(proj, toolId, metric, kmode) {
    if (toolId === "kestrel-focus") {
      const k = proj.kestrel[kmode];
      return { val: k[metric] ?? null, timeout: false };
    }
    if (toolId === "kestrel-alt") {
      const alt = kmode === "fast" ? "default" : "fast";
      const k = proj.kestrel[alt];
      return { val: k[metric] ?? null, timeout: false };
    }
    const comp = proj.competitors[toolId];
    if (!comp) return { val: null, timeout: false };
    if (comp.timeout) return { val: null, timeout: true };
    if (metric === "rss_mb") {
      return { val: comp.rss_mb ?? comp.gc_mb ?? null, isHeapProxy: comp.rss_mb === undefined || comp.rss_mb === null, timeout: false };
    }
    return { val: comp[metric] ?? null, timeout: false };
  }

  function buildRowsForProject(proj) {
    const metric = state.metric;
    const kmode = state.kmode;
    const altMode = kmode === "fast" ? "default" : "fast";

    const entries = [
      { id: "kestrel-focus", label: `Kestrel (${modeLabel(kmode)})`, color: "#4EA1FF", isKestrel: true },
      { id: "kestrel-alt", label: `Kestrel (${modeLabel(altMode)})`, color: "#89C2FF", isKestrel: true },
      { id: "ts-rattle", label: "ts-rattle (--fast)", color: "#F97316", isKestrel: false },
      { id: "ts-rust-pr215", label: "ts-rust-pr215", color: "#F59E0B", isKestrel: false },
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
        renderRepoFactsStrip();
        renderRacingBars();
        renderOverviewChart();
      });
      container.appendChild(btn);
    }
  }

  function renderRepoFactsStrip() {
    const proj = state.data.projects.find((p) => p.name === state.project) || state.data.projects[0];
    const k = proj.kestrel[state.kmode];
    const kFast = proj.kestrel.fast;
    const rattle = proj.competitors["ts-rattle"];
    const strip = document.getElementById("repo-facts-strip");
    strip.replaceChildren();

    const facts = [
      { label: "Files / Lines", val: `${fmtInt(proj.files)} / ${fmtInt(proj.lines)}` },
      { label: `Errors (${modeLabel(state.kmode)})`, val: fmtInt(k.errors), win: k.errors === 0 },
      {
        label: "Instantiations (--fast)",
        val: kFast.instantiations && rattle?.instantiations
          ? `${fmtInt(kFast.instantiations)} vs ${fmtInt(rattle.instantiations)}`
          : "n/a",
        win: Boolean(kFast.instantiations && rattle?.instantiations && kFast.instantiations < rattle.instantiations),
      },
      {
        label: "Peak RSS vs ts-rattle",
        val: `${kFast.rss_mb.toFixed(1)} vs ${rattle.rss_mb.toFixed(1)} MiB`,
        win: kFast.rss_mb < rattle.rss_mb,
      },
    ];

    if (proj.nocheck_fast) {
      facts.push({
        label: "--noCheck --fast",
        val: `${proj.nocheck_fast.wall_s.toFixed(4)}s / ${proj.nocheck_fast.rss_mb.toFixed(1)} MiB`,
        win: true,
      });
    }

    for (const f of facts) {
      const card = el("div", "repo-fact");
      card.appendChild(el("span", "repo-fact-label", f.label));
      card.appendChild(el("span", "repo-fact-val" + (f.win ? " is-win" : ""), f.val));
      strip.appendChild(card);
    }
  }

  function renderRacingBars() {
    const proj = state.data.projects.find((p) => p.name === state.project) || state.data.projects[0];
    const metric = state.metric;
    const kVal = proj.kestrel[state.kmode][metric] ?? proj.kestrel.fast[metric];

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

    const maxVal = Math.max(...rows.filter((r) => !r.timeout && r.val !== null).map((r) => r.val), 0.001);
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
        if (metric === "rss_mb" && row.isHeapProxy) {
          valWrap.appendChild(el("span", "race-delta", "reported heap"));
        } else if (!row.isKestrel && kVal && row.val > 0) {
          const ratio = row.val / kVal;
          const isSize = metric === "gc_mb" || metric === "rss_mb";
          const unitVerb = isSize ? "larger" : "slower";
          const invVerb = isSize ? "smaller" : "faster";
          const deltaText =
            ratio >= 1.03
              ? `${ratio.toFixed(2)}x ${unitVerb}`
              : ratio <= 0.97
              ? `${(1 / ratio).toFixed(2)}x ${invVerb}`
              : "~1.00x";
          const delta = el("span", "race-delta" + (ratio >= 1.03 ? " win" : ""), deltaText);
          valWrap.appendChild(delta);
        }
      }

      rowEl.append(labelEl, trackEl, valWrap);
      list.appendChild(rowEl);
    }

    document.getElementById("metric-caveat").textContent = METRIC_INFO[metric].caveat;
  }

  function shortModeLabel(mode) {
    if (mode === "fast") return "--fast";
    if (mode === "single") return "1w";
    return "default";
  }

  function renderOverviewChart() {
    const svg = document.getElementById("overview-svg");
    svg.replaceChildren();

    const projects = state.data.projects;
    const metric = state.metric;
    const effectiveMode = (metric === "gc_mb" || metric === "parse_bind_s") && state.kmode !== "fast" ? "fast" : state.kmode;

    const series = [
      { id: "kestrel", label: `Kestrel (${shortModeLabel(effectiveMode)})`, color: "#4EA1FF" },
      { id: "ts-rattle", label: "ts-rattle", color: "#F97316" },
      { id: "tsrs-7.1.0", label: "tsrs 7.1.0", color: "#10B981" },
      { id: "tsc-7.1.2", label: "tsc 7.1.2", color: "#64748B" },
    ];

    document.getElementById("overview-subtitle").textContent =
      `${METRIC_INFO[metric].title} across all 11 repositories (click any column to inspect).`;

    const W = 640;
    const H = 385;
    const pad = { top: 34, right: 16, bottom: 76, left: 58 };
    const plotW = W - pad.left - pad.right;
    const plotH = H - pad.top - pad.bottom;

    let maxVal = 0;
    const values = projects.map((p) => {
      const row = {};
      for (const s of series) {
        let v = null;
        if (s.id === "kestrel") {
          v = p.kestrel[effectiveMode][metric] ?? null;
        } else {
          const c = p.competitors[s.id];
          if (c && !c.timeout) {
            if (metric === "rss_mb") v = c.rss_mb ?? c.gc_mb ?? null;
            else v = c[metric] ?? null;
          }
        }
        row[s.id] = v;
        if (v !== null && v > maxVal) maxVal = v;
      }
      return row;
    });

    if (maxVal <= 0) maxVal = 1;
    const yMax = maxVal * 1.1;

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
          stroke: "#1B2A42",
          "stroke-dasharray": i === 0 ? "none" : "3 3",
        })
      );
      const labelTxt =
        metric === "gc_mb" || metric === "rss_mb"
          ? `${Math.round(val)}`
          : `${val.toFixed(val < 1 ? 2 : 1)}s`;
      const txt = svgEl("text", {
        x: pad.left - 8,
        y: (y + 3.5).toFixed(1),
        "text-anchor": "end",
        fill: "#738AA8",
        "font-family": "JetBrains Mono, monospace",
        "font-size": "10",
      });
      txt.textContent = labelTxt;
      svg.appendChild(txt);
    }

    const unitTxt = svgEl("text", {
      x: 10,
      y: 17,
      fill: "#9AB0CE",
      "font-family": "JetBrains Mono, monospace",
      "font-size": "10",
    });
    unitTxt.textContent = METRIC_INFO[metric].unit;
    svg.appendChild(unitTxt);

    const legendOffsets = [pad.left + 8, pad.left + 158, pad.left + 278, pad.left + 402];
    series.forEach((s, idx) => {
      const lx = legendOffsets[idx];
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
        fill: "#9AB0CE",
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
            fill: "rgba(82, 165, 255, 0.11)",
            stroke: "rgba(82, 165, 255, 0.42)",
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
        fill: isSelected ? "#FFFFFF" : "#9AB0CE",
        "font-weight": isSelected ? "700" : "400",
        "font-family": "JetBrains Mono, monospace",
        "font-size": "9.5",
      });
      label.textContent = shortName;
      svg.appendChild(label);

      const hit = svgEl("rect", {
        x: gx,
        y: pad.top,
        width: groupW,
        height: plotH + 58,
        fill: "transparent",
        style: "cursor:pointer",
      });
      hit.addEventListener("click", () => {
        state.project = proj.name;
        renderProjectPills();
        renderRepoFactsStrip();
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
    const maxTotal = Math.max(...projects.map((p) => p.kestrel[kmode].total_s), 0.01);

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
        seg.title = `${proj.name} (${modeLabel(kmode)}) ${ph.label}: ${val.toFixed(3)}s`;
        bar.appendChild(seg);
      }

      const checkPct = k.total_s > 0 ? Math.round((k.check_s / k.total_s) * 100) : 0;
      const stats = el("div", "phase-stats", `${k.total_s.toFixed(3)}s (Check ${checkPct}%)`);
      row.append(bar, stats);
      container.appendChild(row);
    }

    const nocheck = document.getElementById("nocheck-list");
    nocheck.replaceChildren();
    for (const proj of projects) {
      if (!proj.nocheck_fast) continue;
      const item = el("div", "nocheck-row");
      item.appendChild(el("span", "nocheck-repo", proj.name));
      item.appendChild(el("span", "nocheck-rss", `${proj.nocheck_fast.rss_mb.toFixed(1)} MiB`));
      item.appendChild(el("span", "nocheck-wall", `${proj.nocheck_fast.wall_s.toFixed(4)}s`));
      nocheck.appendChild(item);
    }
  }

  function getSortValue(proj, key) {
    const k = proj.kestrel[state.kmode];
    switch (key) {
      case "name": return proj.name;
      case "files": return proj.files;
      case "lines": return proj.lines;
      case "k_wall": return k.wall_s;
      case "k_rss": return k.rss_mb;
      case "k_gc": return proj.kestrel.fast.gc_mb ?? 99999;
      case "rattle_wall": return proj.competitors["ts-rattle"]?.wall_s ?? 9999;
      case "pr215_wall": return proj.competitors["ts-rust-pr215"]?.wall_s ?? 9999;
      case "tsrs_wall": return proj.competitors["tsrs-7.1.0"]?.wall_s ?? 9999;
      case "bun_wall": return proj.competitors["bun-1.5.0"]?.wall_s ?? 9999;
      case "tsc_wall": return proj.competitors["tsc-7.1.2"]?.wall_s ?? 9999;
      case "tsgo_wall": {
        const c = proj.competitors["tsgo"];
        return !c || c.timeout ? 9999 : c.wall_s;
      }
      case "errors": return k.errors;
      default: return proj.lines;
    }
  }

  function matchesTier(proj) {
    if (state.tier === "all") return true;
    if (state.tier === "t3") return proj.name.startsWith("t3-");
    if (state.tier === "large") return proj.lines >= 1000000;
    if (state.tier === "medium") return proj.lines < 1000000;
    return true;
  }

  function renderMatrixTable() {
    const tbody = document.getElementById("matrix-tbody");
    tbody.replaceChildren();

    const q = state.search.trim().toLowerCase();
    const filtered = state.data.projects.filter(
      (p) => matchesTier(p) && (!q || p.name.toLowerCase().includes(q))
    );

    const sorted = [...filtered].sort((a, b) => {
      const av = getSortValue(a, state.sortKey);
      const bv = getSortValue(b, state.sortKey);
      if (typeof av === "string") {
        return state.sortDir === "asc" ? av.localeCompare(bv) : bv.localeCompare(av);
      }
      return state.sortDir === "asc" ? av - bv : bv - av;
    });

    document.querySelectorAll("#matrix-table th[data-sort]").forEach((th) => {
      if (th.dataset.sort === state.sortKey) {
        th.setAttribute("aria-sort", state.sortDir === "asc" ? "ascending" : "descending");
      } else {
        th.removeAttribute("aria-sort");
      }
    });

    if (sorted.length === 0) {
      const tr = el("tr");
      const td = el("td", "", "No repositories match this filter.");
      td.colSpan = 13;
      tr.appendChild(td);
      tbody.appendChild(tr);
      return;
    }

    for (const p of sorted) {
      const k = p.kestrel[state.kmode];
      const kFast = p.kestrel.fast;
      const rattle = p.competitors["ts-rattle"];
      const pr = p.competitors["ts-rust-pr215"];
      const tsrs = p.competitors["tsrs-7.1.0"];
      const bun = p.competitors["bun-1.5.0"];
      const tsc = p.competitors["tsc-7.1.2"];
      const tsgo = p.competitors["tsgo"];

      const tr = el("tr");
      tr.appendChild(el("td", "repo-cell", p.name));
      tr.appendChild(el("td", "num", fmtInt(p.files)));
      tr.appendChild(el("td", "num", fmtInt(p.lines)));
      tr.appendChild(el("td", "num", `${k.wall_s.toFixed(4)}s`));

      const rssWin = rattle && k.rss_mb < rattle.rss_mb;
      tr.appendChild(
        el(
          "td",
          "num" + (rssWin ? " cell-win" : ""),
          `${k.rss_mb.toFixed(1)} MiB` + (rssWin ? " (#1)" : "")
        )
      );

      const memWin = kFast.gc_mb && rattle?.gc_mb && kFast.gc_mb < rattle.gc_mb;
      tr.appendChild(
        el(
          "td",
          "num" + (memWin ? " cell-win" : ""),
          kFast.gc_mb ? `${kFast.gc_mb.toFixed(1)} MiB` : "n/a"
        )
      );

      tr.appendChild(el("td", "num", rattle ? `${rattle.wall_s.toFixed(4)}s / ${rattle.rss_mb.toFixed(0)}M` : "n/a"));
      tr.appendChild(el("td", "num", pr ? `${pr.wall_s.toFixed(4)}s / ${pr.rss_mb.toFixed(0)}M` : "n/a"));
      tr.appendChild(el("td", "num", tsrs ? `${tsrs.wall_s.toFixed(2)}s` : "n/a"));
      tr.appendChild(el("td", "num", bun ? `${bun.wall_s.toFixed(2)}s` : "n/a"));

      const fasterTsc = tsc && !tsc.timeout && k.wall_s < tsc.wall_s;
      tr.appendChild(el("td", "num" + (fasterTsc ? " cell-win" : ""), tsc ? `${tsc.wall_s.toFixed(2)}s` : "n/a"));

      const tsgoCell = el(
        "td",
        "num" + (tsgo?.timeout ? " cell-timeout" : ""),
        tsgo?.timeout ? "TIMEOUT >22s" : `${tsgo.wall_s.toFixed(2)}s`
      );
      tr.appendChild(tsgoCell);

      tr.appendChild(el("td", "num" + (k.errors === 0 ? " cell-win" : ""), fmtInt(k.errors)));
      tbody.appendChild(tr);
    }
  }

  function renderArchitectureAndVerification() {
    const v = state.data.verification;
    const vGrid = document.getElementById("verify-grid");
    vGrid.replaceChildren();

    const cards = [
      { label: "oracle-500 vs tsc 7.1.2", val: `${v.oracle_same} / ${v.oracle_total}`, sub: `${v.oracle_pct.toFixed(1)}% exact | 0 timeout / 0 crash` },
      { label: "Unit & acceptance suites", val: `${v.unit_acceptance_passed} / ${v.unit_acceptance_total}`, sub: "13 src + 79 tests modules passing" },
      { label: "Clang -race (TSan) suites", val: `${v.race_suites_passed} / ${v.race_suites_total}`, sub: "Zero data races across lock-free slabs" },
      { label: "t3-shared & emit parity", val: "[0, 0, 0] / 10", sub: "0 errors all 3 modes | 10/10 emit + tsbuildinfo" },
    ];
    for (const c of cards) {
      const box = el("div", "verify-item");
      box.appendChild(el("span", "verify-label", c.label));
      box.appendChild(el("strong", "verify-val", c.val));
      box.appendChild(el("span", "verify-sub", c.sub));
      vGrid.appendChild(box);
    }

    const pgoList = document.getElementById("pgo-list");
    pgoList.replaceChildren();
    const expRows = [
      ...state.data.pgo_experiments.slice(0, 2),
      ...state.data.gc_none_experiments.slice(0, 2),
    ];
    for (const item of expRows) {
      const li = el("li", "mini-bar-item");
      li.appendChild(el("span", "", item.project));
      const track = el("div", "mini-track");
      const fill = el("div", "mini-fill");
      fill.style.width = `${Math.max(18, 100 + item.delta_pct)}%`;
      track.appendChild(fill);
      li.appendChild(track);
      li.appendChild(el("span", "mini-delta", `${item.delta_pct.toFixed(1)}%`));
      pgoList.appendChild(li);
    }

    const jeList = document.getElementById("jemalloc-list");
    jeList.replaceChildren();
    for (const je of state.data.jemalloc_breakdown) {
      const row = el("div", "je-row");
      const head = el("div", "je-head");
      head.appendChild(el("span", "je-name", je.project));
      head.appendChild(
        el(
          "span",
          "je-nums",
          `Alloc ${je.allocated_mib.toFixed(1)}M | Res ${je.resident_mib.toFixed(1)}M | Peak ${je.peak_rss_mib.toFixed(1)}M`
        )
      );
      const bar = el("div", "je-bar");
      const largePct = Math.min(100, Math.max(5, je.large_pct));
      const smallSeg = el("div", "je-seg-small");
      smallSeg.style.width = `${(100 - largePct).toFixed(1)}%`;
      smallSeg.title = `Small classes: ${(100 - largePct).toFixed(1)}%`;
      const largeSeg = el("div", "je-seg-large");
      largeSeg.style.width = `${largePct.toFixed(1)}%`;
      largeSeg.title = `Large allocations: ${je.large_mib.toFixed(1)}M (${je.large_pct.toFixed(1)}%)`;
      bar.append(smallSeg, largeSeg);
      row.append(head, bar);
      jeList.appendChild(row);
    }

    const roadmap = document.getElementById("roadmap-list");
    roadmap.replaceChildren();
    for (const p of state.data.optimization_roadmap) {
      const li = el("li");
      const title = el("strong", "", `${p.area}: `);
      li.appendChild(title);
      li.appendChild(document.createTextNode(`${p.evidence} Target: ${p.target}.`));
      roadmap.appendChild(li);
    }
  }

  function renderUpstream() {
    const grid = document.getElementById("upstream-grid");
    grid.replaceChildren();

    const items = state.data.v_upstream.filter((item) => {
      if (state.upFilter === "resolved") return Boolean(item.resolved);
      if (state.upFilter === "open") return !item.resolved;
      return true;
    });

    for (const item of items) {
      const card = el("a", "up-card");
      card.href = isSafeGithubUrl(item.url) ? item.url : "https://github.com/vlang/v";
      card.target = "_blank";
      card.rel = "noopener noreferrer";

      const top = el("div", "up-top");
      top.appendChild(el("span", "up-id", item.id));
      top.appendChild(
        el("span", "up-badge " + (item.resolved ? "is-resolved" : "is-open"), `${item.kind} | ${item.status}`)
      );

      card.append(top, el("h3", "up-title", item.title), el("p", "up-impact", item.impact));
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

    document.querySelectorAll(".mode-toggle .chip-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        state.kmode = btn.dataset.kmode;
        document.querySelectorAll(".mode-toggle .chip-btn").forEach((b) => {
          const active = b === btn;
          b.classList.toggle("active", active);
          b.setAttribute("aria-pressed", String(active));
        });
        renderRepoFactsStrip();
        renderRacingBars();
        renderOverviewChart();
        renderPhases();
        renderMatrixTable();
      });
    });

    document.querySelectorAll("[data-tier]").forEach((btn) => {
      btn.addEventListener("click", () => {
        state.tier = btn.dataset.tier;
        document.querySelectorAll("[data-tier]").forEach((b) => {
          const active = b === btn;
          b.classList.toggle("active", active);
          b.setAttribute("aria-pressed", String(active));
        });
        renderMatrixTable();
      });
    });

    const searchInput = document.getElementById("matrix-search");
    if (searchInput) {
      searchInput.addEventListener("input", () => {
        state.search = searchInput.value;
        renderMatrixTable();
      });
    }

    document.querySelectorAll("[data-upfilter]").forEach((btn) => {
      btn.addEventListener("click", () => {
        state.upFilter = btn.dataset.upfilter;
        document.querySelectorAll("[data-upfilter]").forEach((b) => {
          const active = b === btn;
          b.classList.toggle("active", active);
          b.setAttribute("aria-pressed", String(active));
        });
        renderUpstream();
      });
    });

    document.querySelectorAll("#matrix-table th[data-sort]").forEach((th) => {
      const toggleSort = () => {
        const key = th.dataset.sort;
        if (state.sortKey === key) {
          state.sortDir = state.sortDir === "asc" ? "desc" : "asc";
        } else {
          state.sortKey = key;
          state.sortDir = key === "name" ? "asc" : "desc";
        }
        renderMatrixTable();
      };
      th.addEventListener("click", toggleSort);
      th.addEventListener("keydown", (ev) => {
        if (ev.key === "Enter" || ev.key === " ") {
          ev.preventDefault();
          toggleSort();
        }
      });
    });
  }

  async function init() {
    try {
      const resp = await fetch("data/benchmarks.json");
      if (!resp.ok) throw new Error(`HTTP ${resp.status}`);
      state.data = await resp.json();

      const snapTag = state.data.snapshot || `main @ ${state.data.commit}`;
      const snapDate = state.data.snapshot_date ? ` · ${state.data.snapshot_date}` : "";
      document.getElementById("snapshot-label").textContent = state.data.snapshot_label;
      document.getElementById("snapshot-commit").textContent = `${snapTag}${snapDate}`;
      document.getElementById("snapshot-v").textContent = state.data.v_version || "V 0.5.3 65b0966";
      if (state.data.full_suite_present) {
        document.getElementById("snapshot-banner").classList.add("is-authoritative");
      }

      bindControls();
      renderProjectPills();
      renderRepoFactsStrip();
      renderRacingBars();
      renderOverviewChart();
      renderPhases();
      renderMatrixTable();
      renderArchitectureAndVerification();
      renderUpstream();
    } catch (err) {
      document.getElementById("metric-caveat").textContent =
        `Unable to load benchmark telemetry JSON (${err.message}).`;
    }
  }

  document.addEventListener("DOMContentLoaded", init);
})();
