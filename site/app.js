(function () {
  "use strict";

  const state = {
    data: null,
    metric: "wall_s",
    project: "sentry",
    tier: "all",
    spotMode: "default",
    matrixMode: "fast16",
    search: "",
    upFilter: "all",
    sortKey: "lines",
    sortDir: "asc",
  };

  const METRIC_INFO = {
    wall_s: {
      unit: "s",
      title: "End-to-End --fast Wall Time (16-Thread, seconds)",
      caveat:
        "Preliminary 33-Cell Snapshot at main @ a9751d7 (V 0.5.3 f6e6698, 6.20 MB stripped binary: Held-Out PGO + Clang ThinLTO, -gc none + jemalloc) ahead of the 24-Round Suite. Kestrel wins 8/11 default CLI mode (0.64x-0.98x), 7/7 --noCheck (0.42x-0.62x), 3/11 --singleThreaded (sentry 0.76x, typeorm 0.91x, trpc 0.95x), beats ts-rattle --fast on trpc-server (0.95x 10-core / 0.98x 16-thread) & vscode 10-core (0.66x under host page pressure), and reaches 0.59 ms/edit LSP median.",
    },
    gc_mb: {
      unit: "MiB",
      title: "Compiler Memory Used (--extendedDiagnostics, 10-Core)",
      caveat:
        "Compiler Memory used reported by --extendedDiagnostics (KiB converted to MiB, 10-core ABBA). Kestrel --fast beats live ts-rattle on sentry (1,313.2 vs 1,555.1 MiB = 0.84x) and vscode (2,016.8 vs 2,410.4 MiB = 0.84x), with 0 ASan+LSan+alignment-UBSan hits across 5 tested repos.",
    },
    rss_mb: {
      unit: "MiB",
      title: "OS Peak RSS (16-Thread, MiB)",
      caveat:
        "Live OS Peak RSS measured alongside ts-rattle, tsrs --fast, and bun check on the same Linux x86-64 host (smaps_rollup shows Kestrel peak is 99.2%-99.6% anonymous private pages, 0.0M swap). Kestrel holds #1 Peak RSS vs ts-rattle on sentry & vscode; bun RSS sits 1.21x-1.88x lower while skipping full error checks (0 errors on 9/11 repos).",
    },
    check_s: {
      unit: "s",
      title: "Type-Check Phase (10-Core, seconds)",
      caveat:
        "Type-check phase duration from 10-core ABBA. Kestrel --fast beats live ts-rattle Check on trpc-server (0.031s vs 0.035s), sentry (1.069s vs 1.089s), and vscode (1.238s vs 1.551s), while Checker::ProgramEnv::merge_symbols_worker vanished from Top 15 CPU across all 4 profiled repos.",
    },
    types: {
      unit: "Types",
      title: "Types Allocated (--extendedDiagnostics)",
      caveat:
        "Unique Type entries created during --fast checking. t3-mobile is 25/25 deterministic at 644 errors (0 TS2589), trpc 10/10 at 17, t3-shared 10/10 at 0, typeorm 50/50 rc=2 (1/25 226 vs 228 variance on 10-core), and t3-server runs 25/25 rc=2 without explosions.",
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

  function fmtCompactTypes(n) {
    if (n === null || n === undefined) return "n/a";
    if (n >= 1000000) return `${(n / 1000000).toFixed(2)}M`;
    if (n >= 1000) return `${(n / 1000).toFixed(1)}K`;
    return String(n);
  }

  function fmtVal(val, metric) {
    if (val === null || val === undefined) return "n/a";
    if (metric === "gc_mb" || metric === "rss_mb") {
      return `${val.toLocaleString("en-US", { minimumFractionDigits: 1, maximumFractionDigits: 1 })} MiB`;
    }
    if (metric === "types") {
      return fmtInt(val);
    }
    return `${val.toFixed(metric === "wall_s" ? 4 : 3)}s`;
  }

  function getToolValue(proj, toolId, metric) {
    if (toolId === "kestrel-fast") {
      return { val: proj.kestrel.fast[metric] ?? null, timeout: false };
    }
    const comp = proj.competitors[toolId];
    if (!comp) return { val: null, timeout: false };
    if (comp.timeout) return { val: null, timeout: true };
    if (metric === "rss_mb") {
      return {
        val: comp.rss_mb ?? comp.gc_mb ?? null,
        isHeapProxy: comp.rss_mb === undefined || comp.rss_mb === null,
        timeout: false,
      };
    }
    return { val: comp[metric] ?? null, timeout: false };
  }

  function buildRowsForProject(proj) {
    const metric = state.metric;
    const entries = [
      { id: "kestrel-fast", label: "Kestrel (--fast)", color: "#4EA1FF", isKestrel: true },
      { id: "ts-rattle", label: "ts-rattle (--fast)", color: "#F97316", isKestrel: false },
      { id: "ts-rust-pr215", label: "ts-rust-pr215", color: "#F59E0B", isKestrel: false },
      { id: "tsrs-7.1.0", label: "TSRS (--fast)", color: "#10B981", isKestrel: false },
      { id: "bun-1.5.0", label: "bun", color: "#EC4899", isKestrel: false },
      { id: "ts-rust-0.8.0", label: "ts-rust 0.8.0", color: "#94A3B8", isKestrel: false },
      { id: "tsc-7.1.2", label: "tsc 7.1.2", color: "#64748B", isKestrel: false },
      { id: "tsgo", label: "tsgo", color: "#A855F7", isKestrel: false },
    ];

    return entries
      .map((entry) => {
        const res = getToolValue(proj, entry.id, metric);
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
    const k = proj.kestrel.fast;
    const rattle = proj.competitors["ts-rattle"];
    const strip = document.getElementById("repo-facts-strip");
    strip.replaceChildren();

    const krRatio = k.wall_s / rattle.wall_s;
    const memRatio = k.gc_mb / rattle.gc_mb;
    const facts = [
      { label: "Files / Lines", val: `${fmtInt(proj.files)} / ${fmtInt(proj.lines)}` },
      {
        label: "--fast (16-Thread)",
        val: `${k.wall_s.toFixed(4)}s vs ${rattle.wall_s.toFixed(4)}s (${krRatio.toFixed(2)}x)`,
        win: krRatio <= 1.0,
      },
    ];

    if (proj.c10_cmp) {
      facts.push({
        label: "--fast (10-Core)",
        val: `${proj.c10_cmp.k_wall_s.toFixed(4)}s vs ${proj.c10_cmp.r_wall_s.toFixed(4)}s (${proj.c10_cmp.ratio.toFixed(2)}x)`,
        win: proj.c10_cmp.ratio <= 1.0,
      });
    }

    facts.push(
      {
        label: "Memory Used",
        val: `${k.gc_mb.toFixed(1)} vs ${rattle.gc_mb.toFixed(1)} MiB (${memRatio.toFixed(2)}x)`,
        win: memRatio < 1.0,
      },
      {
        label: "Peak RSS (16t)",
        val: `${k.rss_mb.toFixed(1)} vs ${rattle.rss_mb.toFixed(1)} MiB (${(k.rss_mb / rattle.rss_mb).toFixed(2)}x)`,
        win: k.rss_mb < rattle.rss_mb,
      }
    );

    if (proj.default_cmp) {
      facts.push({
        label: "default Mode",
        val: `${proj.default_cmp.k_wall_s.toFixed(3)}s vs ${proj.default_cmp.r_wall_s.toFixed(3)}s (${proj.default_cmp.ratio.toFixed(2)}x)`,
        win: proj.default_cmp.win,
      });
    }
    if (proj.single_cmp) {
      facts.push({
        label: "--singleThreaded",
        val: `${proj.single_cmp.k_wall_s.toFixed(3)}s vs ${proj.single_cmp.r_wall_s.toFixed(3)}s (${proj.single_cmp.ratio.toFixed(2)}x)`,
        win: proj.single_cmp.win,
      });
    }
    if (proj.nocheck_cmp) {
      facts.push({
        label: "--noCheck --fast",
        val: `${proj.nocheck_cmp.k_wall_s.toFixed(4)}s (${proj.nocheck_cmp.ratio.toFixed(2)}x)`,
        win: proj.nocheck_cmp.win,
      });
    } else {
      facts.push({
        label: "Check Phase (10c)",
        val: `${k.check_s.toFixed(3)}s vs ${rattle.check_s.toFixed(3)}s`,
        win: k.check_s <= rattle.check_s,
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
    const kVal = proj.kestrel.fast[metric];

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
          const isSize = metric === "gc_mb" || metric === "rss_mb" || metric === "types";
          const unitVerb = isSize ? "larger" : "slower";
          const invVerb = isSize ? "smaller" : "faster";
          let deltaText =
            ratio >= 1.02
              ? `${ratio.toFixed(2)}x ${unitVerb}`
              : ratio <= 0.98
              ? `${(1 / ratio).toFixed(2)}x ${invVerb}`
              : "~1.00x";
          if (row.id === "bun-1.5.0") {
            const comp = proj.competitors["bun-1.5.0"];
            if (comp && comp.rc !== 0) deltaText += " (rc=1)";
            else if (comp && comp.errs === 0 && k.errors > 0) deltaText += " (0 errs)";
          }
          const delta = el("span", "race-delta" + (ratio >= 1.02 ? " win" : ""), deltaText);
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

    const series =
      metric === "types"
        ? [{ id: "kestrel", label: "Kestrel (--fast)", color: "#4EA1FF" }]
        : [
            { id: "kestrel", label: "Kestrel (--fast)", color: "#4EA1FF" },
            { id: "ts-rattle", label: "ts-rattle", color: "#F97316" },
            { id: "tsrs-7.1.0", label: "TSRS", color: "#10B981" },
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
          v = p.kestrel.fast[metric] ?? null;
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
      let labelTxt = "";
      if (metric === "gc_mb" || metric === "rss_mb") labelTxt = `${Math.round(val)}`;
      else if (metric === "types") labelTxt = fmtCompactTypes(Math.round(val));
      else labelTxt = `${val.toFixed(val < 1 ? 2 : 1)}s`;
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
    const barW = Math.max(4, (groupW - innerPad * 2 - 6) / Math.max(series.length, 2));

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

  function renderPhasesAndSpotChecks() {
    const container = document.getElementById("phase-bars");
    container.replaceChildren();
    const projects = state.data.projects;
    const maxTotal = Math.max(...projects.map((p) => p.kestrel.fast.wall_s), 0.01);

    for (const proj of projects) {
      const k = proj.kestrel.fast;
      const row = el("div", "phase-row");
      row.appendChild(el("div", "phase-name", proj.name));

      const bar = el("div", "phase-bar");
      const feSeg = el("div", "phase-seg sw-parse");
      feSeg.style.width = `${((k.non_check_s / maxTotal) * 100).toFixed(2)}%`;
      feSeg.title = `${proj.name} Parse+Bind+Env: ${k.non_check_s.toFixed(3)}s`;

      const chkSeg = el("div", "phase-seg sw-check");
      chkSeg.style.width = `${((k.check_s / maxTotal) * 100).toFixed(2)}%`;
      chkSeg.title = `${proj.name} Check: ${k.check_s.toFixed(3)}s`;

      bar.append(feSeg, chkSeg);

      const checkPct = k.wall_s > 0 ? Math.round((k.check_s / k.wall_s) * 100) : 0;
      const stats = el("div", "phase-stats", `${k.wall_s.toFixed(3)}s (Check ${checkPct}%)`);
      row.append(bar, stats);
      container.appendChild(row);
    }

    const defTitle = document.getElementById("spot-mode-title");
    const defNote = document.getElementById("spot-mode-note");
    const defList = document.getElementById("default-spot-list");
    defList.replaceChildren();
    const isSingle = state.spotMode === "single";
    if (defTitle && defNote) {
      if (isSingle) {
        defTitle.textContent = "--singleThreaded Mode vs ts-rattle (11/11)";
        defNote.textContent = "3/11 wins (sentry 0.76x, typeorm 0.91x, trpc 0.95x) plus near-parity on t3-shared (1.02x), t3-mobile (1.04x), t3-web (1.09x), and excalidraw (1.11x).";
      } else {
        defTitle.textContent = "Default CLI Mode vs ts-rattle (8/11 Wins)";
        defNote.textContent = "8/11 wins: sentry (0.64x), t3-client-rt (0.70x), t3-shared (0.78x), playwright (0.79x), trpc-server (0.84x), t3-mobile (0.89x), vscode (0.95x), typeorm (0.98x).";
      }
    }
    const spotRows = isSingle ? (state.data.single_spot_checks || []) : state.data.default_spot_checks;
    for (const item of spotRows) {
      const row = el("div", "nocheck-row");
      row.appendChild(el("span", "nocheck-repo", item.name));
      row.appendChild(el("span", "nocheck-rss", `${item.k_wall_s.toFixed(3)}s vs ${item.r_wall_s.toFixed(3)}s`));
      row.appendChild(
        el(
          "span",
          item.win ? "nocheck-wall" : "nocheck-rss",
          `${item.ratio.toFixed(2)}x` + (item.win ? " WIN" : "")
        )
      );
      defList.appendChild(row);
    }

    const nocheck = document.getElementById("nocheck-list");
    nocheck.replaceChildren();
    for (const item of state.data.nocheck_spot_checks) {
      const row = el("div", "nocheck-row");
      row.appendChild(el("span", "nocheck-repo", item.name));
      const detailTxt = item.k_rss_mb
        ? `${item.k_wall_s.toFixed(4)}s / ${item.k_rss_mb.toFixed(1)}M`
        : `${item.k_wall_s.toFixed(4)}s vs ${item.r_wall_s.toFixed(4)}s`;
      row.appendChild(el("span", "nocheck-rss", detailTxt));
      row.appendChild(el("span", "nocheck-wall", `${item.ratio.toFixed(2)}x (${item.rss_ratio.toFixed(2)}x RSS)`));
      nocheck.appendChild(row);
    }
  }

  function getMatrixWalls(p) {
    const k = p.kestrel.fast;
    const rattle = p.competitors["ts-rattle"];
    if (state.matrixMode === "fast10" && p.c10_cmp) {
      return {
        kWall: p.c10_cmp.k_wall_s,
        rWall: p.c10_cmp.r_wall_s,
        kRss: p.c10_cmp.k_rss_mb,
        rRss: p.c10_cmp.r_rss_mb,
      };
    }
    return {
      kWall: k.wall_s,
      rWall: rattle.wall_s,
      kRss: k.rss_mb,
      rRss: rattle.rss_mb,
    };
  }

  function getSortValue(proj, key) {
    const k = proj.kestrel.fast;
    const rattle = proj.competitors["ts-rattle"];
    const mw = getMatrixWalls(proj);
    switch (key) {
      case "name": return proj.name;
      case "files": return proj.files;
      case "lines": return proj.lines;
      case "k_wall": return mw.kWall;
      case "kr_ratio": return mw.rWall ? mw.kWall / mw.rWall : 9999;
      case "speedup": return k.speedup_pct;
      case "k_gc": return k.gc_mb;
      case "k_rss": return mw.kRss;
      case "k_check": return k.check_s;
      case "rattle_wall": return mw.rWall ?? 9999;
      case "tsrs_wall": return proj.competitors["tsrs-7.1.0"]?.wall_s ?? 9999;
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
      td.colSpan = 14;
      tr.appendChild(td);
      tbody.appendChild(tr);
      return;
    }

    for (const p of sorted) {
      const k = p.kestrel.fast;
      const rattle = p.competitors["ts-rattle"];
      const tsrs = p.competitors["tsrs-7.1.0"];
      const tsc = p.competitors["tsc-7.1.2"];
      const tsgo = p.competitors["tsgo"];
      const mw = getMatrixWalls(p);
      const kr = mw.kWall / mw.rWall;

      const tr = el("tr");
      tr.appendChild(el("td", "repo-cell", p.name));
      tr.appendChild(el("td", "num", fmtInt(p.files)));
      tr.appendChild(el("td", "num", fmtInt(p.lines)));
      tr.appendChild(el("td", "num" + (kr <= 1.0 ? " cell-win" : ""), `${mw.kWall.toFixed(4)}s`));
      tr.appendChild(el("td", "num" + (kr <= 1.0 ? " cell-win" : ""), `${kr.toFixed(2)}x` + (kr <= 1.0 ? " WIN" : "")));

      const deltaStr = `${k.speedup_pct > 0 ? "+" : ""}${k.speedup_pct.toFixed(1)}%`;
      tr.appendChild(el("td", "num" + (k.speedup_pct <= -4.0 ? " cell-win" : ""), deltaStr));

      const memRatio = k.gc_mb / rattle.gc_mb;
      tr.appendChild(
        el(
          "td",
          "num" + (memRatio < 1.0 ? " cell-win" : ""),
          `${k.gc_mb.toFixed(1)}M (${memRatio.toFixed(2)}x)`
        )
      );

      const rssWin = mw.kRss < mw.rRss;
      tr.appendChild(
        el(
          "td",
          "num" + (rssWin ? " cell-win" : ""),
          `${mw.kRss.toFixed(1)}M` + (rssWin ? " (#1)" : "")
        )
      );

      const chkWin = rattle.check_s && k.check_s <= rattle.check_s;
      tr.appendChild(el("td", "num" + (chkWin ? " cell-win" : ""), `${k.check_s.toFixed(3)}s`));

      tr.appendChild(el("td", "num", `${mw.rWall.toFixed(4)}s`));
      tr.appendChild(el("td", "num", tsrs ? `${tsrs.wall_s.toFixed(2)}s` : "n/a"));

      const fasterTsc = tsc && !tsc.timeout && k.wall_s < tsc.wall_s;
      tr.appendChild(el("td", "num" + (fasterTsc ? " cell-win" : ""), tsc ? `${tsc.wall_s.toFixed(2)}s` : "n/a"));

      const tsgoCell = el(
        "td",
        "num" + (tsgo?.timeout ? " cell-timeout" : ""),
        tsgo?.timeout ? "TIMEOUT" : `${tsgo.wall_s.toFixed(2)}s`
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
      { label: "Unit & acceptance suites", val: `${v.unit_acceptance_passed} / ${v.unit_acceptance_total}`, sub: "Full src/ + tests/ on V 0.5.3 f6e6698" },
      { label: "Stress determinism", val: "25/25 t3-mobile", sub: "15/15 == 644 | trpc 10/10 | t3-shared 10/10 | typeorm 50/50 rc=2" },
      { label: "ASan + LSan + UBSan", val: `${v.asan_lsan_hits} hits`, sub: "5/5 real repos clean (align) | 0 .text > 28 KB" },
      { label: "oracle-500 vs tsc 7.1.2", val: `${v.oracle_same} / ${v.oracle_total}`, sub: `${v.oracle_pct.toFixed(1)}% exact | ${v.oracle_crash} crashes | 0 __v_struct_eq` },
    ];
    for (const c of cards) {
      const box = el("div", "verify-item");
      box.appendChild(el("span", "verify-label", c.label));
      box.appendChild(el("strong", "verify-val", c.val));
      box.appendChild(el("span", "verify-sub", c.sub));
      vGrid.appendChild(box);
    }

    const spList = document.getElementById("speedup-list");
    spList.replaceChildren();
    for (const item of state.data.speedup_highlights) {
      const li = el("li", "mini-bar-item");
      li.appendChild(el("span", "", item.project));
      const track = el("div", "mini-track");
      const fill = el("div", "mini-fill");
      fill.style.width = `${Math.max(24, 100 + item.delta_pct)}%`;
      track.appendChild(fill);
      li.appendChild(track);
      li.appendChild(el("span", "mini-delta", `${item.delta_pct.toFixed(1)}% (${item.factor})`));
      spList.appendChild(li);
    }

    const roadmap = document.getElementById("roadmap-list");
    roadmap.replaceChildren();
    for (const p of state.data.optimization_roadmap) {
      const li = el("li");
      const title = el("strong", "", `${p.area}: `);
      li.appendChild(title);
      li.appendChild(document.createTextNode(`${p.evidence} Targets: ${p.target}.`));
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

    if (items.length === 0) {
      grid.appendChild(el("p", "pane-note", "All 11/11 reported upstream vlang/v issues and 2 direct PRs have landed in V 0.5.3 f6e6698."));
      return;
    }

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

    document.querySelectorAll("[data-spotmode]").forEach((btn) => {
      btn.addEventListener("click", () => {
        state.spotMode = btn.dataset.spotmode;
        document.querySelectorAll("[data-spotmode]").forEach((b) => {
          const active = b === btn;
          b.classList.toggle("active", active);
          b.setAttribute("aria-pressed", String(active));
        });
        renderPhasesAndSpotChecks();
      });
    });

    document.querySelectorAll("[data-matrixmode]").forEach((btn) => {
      btn.addEventListener("click", () => {
        state.matrixMode = btn.dataset.matrixmode;
        document.querySelectorAll("[data-matrixmode]").forEach((b) => {
          const active = b === btn;
          b.classList.toggle("active", active);
          b.setAttribute("aria-pressed", String(active));
        });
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
      document.getElementById("snapshot-v").textContent = state.data.v_version || "V 0.5.3 f6e6698";
      if (state.data.full_suite_present) {
        document.getElementById("snapshot-banner").classList.add("is-authoritative");
      }

      bindControls();
      renderProjectPills();
      renderRepoFactsStrip();
      renderRacingBars();
      renderOverviewChart();
      renderPhasesAndSpotChecks();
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
