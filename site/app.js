(function () {
  "use strict";

  const state = {
    data: null,
    metric: "wall_s",
    project: "sentry",
    tier: "all",
    spotMode: "default",
    matrixMode: "fast",
    search: "",
    upFilter: "all",
    sortKey: "lines",
    sortDir: "asc",
  };

  const METRIC_INFO = {
    wall_s: {
      unit: "s",
      title: "End-to-End --fast Wall Time (seconds)",
      caveat:
        "Verified 33-cell matrix at d7b9c1b (v0.7.18-preview.1), compiled with V 0.5.3 f6e6698, clang 23.1.7, disjoint 7-repo PGO + Clang ThinLTO, -gc none + jemalloc. 1 warmup + 3 counterbalanced rounds via os.wait4 on AMD Ryzen 9 5900X (shared-host load1 range 0.80..5.23, med 2.19; extra checks 1.87 -> 2.69; head-to-head 2.69 -> 1.42). Transparency notes: one spiked cell was rerun once (initial trpc-server --fast spread K=0.7% R=29.2%, K=[0.0591, 0.0595, 0.0592]s, R=[0.0598, 0.0661, 0.0791]s, load1=0.80; rerun 0.0579s vs 0.0666s, 0.869x); direct head-to-head vs v0.7.17-preview.1 won 12/15 wall (0.951x: default 5/5 -9.24% incl. excalidraw -21.60% & t3-web -18.78%, ST 4/5 -2.31%, excalidraw --fast -14.00%; t3-server/vscode --fast +2.60%/+1.56%). t3-web parallel TS2859 stays resolved (0/38 recorded parallel runs; 0/48 incl. ST); sentry keeps TS2859=41 parity (6,384 -> 6,375 ST, -9); excalidraw ST moved 468 -> 469 (+1); zod --fast 10-run check showed 0 panics and error variance 1367..1385 (ST 1389). Results vs ts-rattle: default 11/11 wall (0.833x), 11/11 CPU (0.741x) & 9/11 RSS (0.795x); --fast 1.043x geomean (3/11 wall: sentry 0.768x, trpc-server 0.869x, vscode 0.897x; t3-mobile 1.002x near-tie), 9/11 CPU (0.862x) & 6/11 RSS (0.988x); --singleThreaded 9/11 wall (0.932x), 9/11 CPU (0.944x) & 7/11 RSS (0.953x). vs Bun 1.5.0 (default): 7/11 wall (0.748x), 11/11 CPU (0.409x). vs tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap): 8/8 default (0.279x wall, 3.58x faster, 0.480x RSS) & 8/8 --singleThreaded (0.348x wall, 2.88x faster, 0.563x RSS). --fast --noCheck wins 11/11 (0.517x wall, 0.410x CPU, 0.417x RSS). PGO beats standard ThinLTO 11/11 (0.931x).",
    },
    rss_mb: {
      unit: "MiB",
      title: "OS Peak RSS (MiB)",
      caveat:
        "Peak RSS measured via os.wait4 alongside live ts-rattle (7.2.0-dev.20261208.1), Bun 1.5.0, and tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap) on the same Linux x86_64 host. Kestrel wins Peak RSS vs ts-rattle on 11/11 repos in --fast --noCheck (0.417x geomean, 2.40x less RAM), 9/11 in default (0.795x geomean), 7/11 in --singleThreaded (0.953x geomean), and 6/11 in --fast (0.988x geomean, incl. t3-client-runtime 300.9 vs 311.1 MiB, t3-mobile 491.0 vs 525.7 MiB, t3-web 703.0 vs 739.6 MiB, t3-server 999.5 vs 1,115.0 MiB, sentry 1,172.4 vs 1,598.1 MiB, vscode 1,727.6 vs 2,472.3 MiB, -744.7 MiB). vs tsc 7.1.2 on 8 smaller repos: 8/8 default (0.480x RSS) & 8/8 ST (0.563x RSS). Historical reference tools without Peak RSS fall back to reported heap.",
    },
    check_s: {
      unit: "s",
      title: "Type-Check Phase (--fast, seconds)",
      caveat:
        "Type-check phase duration reported by --extendedDiagnostics in --fast mode (separate diagnostic invocation). Kestrel beats ts-rattle Check on 6/11 repos: trpc-server (0.029s vs 0.032s), typeorm (0.109s vs 0.116s), playwright (0.122s vs 0.130s), t3-mobile (0.225s vs 0.231s), sentry (0.691s vs 1.079s), and vscode (1.249s vs 1.474s), and is within 1ms on t3-client-runtime (0.158s vs 0.157s). t3-server (1.191s vs 0.726s), excalidraw (0.162s vs 0.131s), and t3-web (0.436s vs 0.378s) remain active optimization targets.",
    },
    types: {
      unit: "Types",
      title: "Types Created (--fast, --extendedDiagnostics)",
      caveat:
        "Unique type records created during --fast checking. Kestrel allocates fewer types than ts-rattle on 9/11 repos (all except typeorm 228.1K vs 175.8K and t3-server 1.58M vs 1.41M), including vscode (2.01M vs 2.88M), sentry (1.11M vs 1.90M), t3-web (612.4K vs 745.5K), t3-mobile (424.5K vs 535.7K), playwright (223.0K vs 352.1K), excalidraw (156.2K vs 213.6K), t3-client-runtime (307.0K vs 326.9K), t3-shared (193.5K vs 198.4K), and trpc-server (46.1K vs 73.1K).",
    },
    instantiations: {
      unit: "Inst",
      title: "Type Instantiations (--fast, --extendedDiagnostics)",
      caveat:
        "Generic type instantiations recorded during --fast checking. Kestrel records fewer instantiations than ts-rattle on 10/11 repos (all except typeorm 362.4K vs 314.0K), including sentry (1.20M vs 5.87M), vscode (1.50M vs 3.66M), t3-server (2.84M vs 9.96M), t3-web (971.2K vs 4.47M), t3-mobile (836.2K vs 3.23M), and t3-client-runtime (685.5K vs 2.85M).",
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

  function fmtCompact(n) {
    if (n === null || n === undefined) return "n/a";
    if (n >= 1000000) return `${(n / 1000000).toFixed(2)}M`;
    if (n >= 1000) return `${(n / 1000).toFixed(1)}K`;
    return String(n);
  }

  function fmtVal(val, metric) {
    if (val === null || val === undefined) return "n/a";
    if (metric === "rss_mb") {
      return `${val.toLocaleString("en-US", { minimumFractionDigits: 1, maximumFractionDigits: 1 })} MiB`;
    }
    if (metric === "types" || metric === "instantiations") {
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
      { id: "bun-1.5.0", label: "Bun 1.5.0 (default)", color: "#EC4899", isKestrel: false },
      { id: "tsrs-7.1.0", label: "TSRS 7.1.0 (ref)", color: "#10B981", isKestrel: false },
      { id: "ts-rust-0.8.0", label: "ts-rust 0.8.0 (ref)", color: "#94A3B8", isKestrel: false },
      { id: "tsc-7.1.2", label: "tsc 7.1.2 (ref)", color: "#64748B", isKestrel: false },
      { id: "tsgo", label: "tsgo (ref)", color: "#A855F7", isKestrel: false },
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
    const rssRatio = k.rss_mb / rattle.rss_mb;
    const facts = [
      { label: "Files / Lines", val: `${fmtInt(proj.files)} / ${fmtInt(proj.lines)}` },
      {
        label: "--fast vs ts-rattle",
        val: `${k.wall_s.toFixed(4)}s vs ${rattle.wall_s.toFixed(4)}s (${krRatio.toFixed(3)}x)`,
        win: krRatio <= 1.0,
      },
      {
        label: "--fast Peak RSS",
        val: `${k.rss_mb.toFixed(1)} vs ${rattle.rss_mb.toFixed(1)} MiB (${rssRatio.toFixed(3)}x)`,
        win: k.rss_mb < rattle.rss_mb,
      },
    ];

    if (proj.default_cmp) {
      facts.push({
        label: "default Mode",
        val: `${proj.default_cmp.k_wall_s.toFixed(4)}s vs ${proj.default_cmp.r_wall_s.toFixed(4)}s (${proj.default_cmp.ratio.toFixed(3)}x)`,
        win: proj.default_cmp.win,
      });
    }
    if (proj.single_cmp) {
      facts.push({
        label: "--singleThreaded",
        val: `${proj.single_cmp.k_wall_s.toFixed(4)}s vs ${proj.single_cmp.r_wall_s.toFixed(4)}s (${proj.single_cmp.ratio.toFixed(3)}x)`,
        win: proj.single_cmp.win,
      });
    }
    if (proj.nocheck_cmp) {
      facts.push({
        label: "--fast --noCheck",
        val: `${proj.nocheck_cmp.k_wall_s.toFixed(4)}s (${proj.nocheck_cmp.ratio.toFixed(3)}x, ${proj.nocheck_cmp.rss_ratio.toFixed(3)}x RSS)`,
        win: proj.nocheck_cmp.win,
      });
    }
    if (proj.pgo_cmp) {
      const sp = proj.pgo_cmp.speedup_pct;
      const spTxt = sp >= 0 ? `+${sp.toFixed(1)}%` : `${sp.toFixed(1)}%`;
      facts.push({
        label: "PGO vs Plain ThinLTO",
        val: `${proj.pgo_cmp.pgo_over_plain_wall.toFixed(3)}x (${spTxt})`,
        win: proj.pgo_cmp.pgo_over_plain_wall < 1.0,
      });
    }
    facts.push({
      label: "Kestrel Errors (--fast)",
      val: fmtInt(k.errors),
      win: k.errors === 0,
    });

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
        fillEl.style.background =
          "repeating-linear-gradient(45deg, rgba(239,68,68,0.28), rgba(239,68,68,0.28) 6px, rgba(239,68,68,0.12) 6px, rgba(239,68,68,0.12) 12px)";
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
          const isSize = metric === "rss_mb" || metric === "types" || metric === "instantiations";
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
            else if (comp && comp.errs === 0 && proj.kestrel.fast.errors > 0) deltaText += " (0 errs)";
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
      metric === "types" || metric === "instantiations"
        ? [
            { id: "kestrel", label: "Kestrel (--fast)", color: "#4EA1FF" },
            { id: "ts-rattle", label: "ts-rattle", color: "#F97316" },
          ]
        : metric === "check_s"
        ? [
            { id: "kestrel", label: "Kestrel (--fast)", color: "#4EA1FF" },
            { id: "ts-rattle", label: "ts-rattle", color: "#F97316" },
            { id: "tsc-7.1.2", label: "tsc 7.1.2 (ref)", color: "#64748B" },
          ]
        : [
            { id: "kestrel", label: "Kestrel (--fast)", color: "#4EA1FF" },
            { id: "ts-rattle", label: "ts-rattle", color: "#F97316" },
            { id: "bun-1.5.0", label: "Bun 1.5 (def)", color: "#EC4899" },
            { id: "tsc-7.1.2", label: "tsc 7.1.2 (ref)", color: "#64748B" },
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
      if (metric === "rss_mb") labelTxt = `${Math.round(val)}`;
      else if (metric === "types" || metric === "instantiations") labelTxt = fmtCompact(Math.round(val));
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

    const legendOffsets = [pad.left + 8, pad.left + 152, pad.left + 266, pad.left + 394];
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
        defTitle.textContent = "--singleThreaded Mode vs ts-rattle (9/11 Wall, 7/11 RSS)";
        defNote.textContent =
          "0.932x geomean wall, 0.944x CPU (9/11) & 0.953x geomean RSS (7/11) vs ts-rattle. Wall wins: sentry (0.722x), trpc-server (0.835x), playwright (0.838x), excalidraw (0.862x), typeorm (0.867x), t3-web (0.913x), t3-mobile (0.924x), vscode (0.953x), t3-shared (0.965x). vs tsc 7.1.2 (8 smaller repos): 8/8 wins (0.348x wall, 0.563x RSS).";
      } else {
        defTitle.textContent = "Default CLI Mode vs ts-rattle (11/11 Wall, 9/11 RSS)";
        defNote.textContent =
          "0.833x geomean wall, 0.741x CPU (11/11) & 0.795x geomean Peak RSS (9/11) vs ts-rattle. Wins all 11 repos: sentry (0.613x), t3-client-runtime (0.638x), t3-shared (0.723x), t3-mobile (0.784x), playwright (0.826x), trpc-server (0.908x), t3-web (0.937x), excalidraw (0.938x), t3-server (0.965x), typeorm (0.974x), vscode (0.980x). vs Bun 1.5.0: 7/11 wall (0.748x), 11/11 CPU (0.409x). vs tsc 7.1.2 (8 smaller repos): 8/8 (0.279x wall, 0.480x RSS).";
      }
    }
    const spotRows = isSingle ? state.data.single_spot_checks || [] : state.data.default_spot_checks;
    for (const item of spotRows) {
      const row = el("div", "nocheck-row");
      row.appendChild(el("span", "nocheck-repo", item.name));
      row.appendChild(el("span", "nocheck-rss", `${item.k_wall_s.toFixed(4)}s vs ${item.r_wall_s.toFixed(4)}s`));
      row.appendChild(
        el(
          "span",
          item.win ? "nocheck-wall" : "nocheck-rss",
          `${item.ratio.toFixed(3)}x` + (item.win ? " WIN" : "")
        )
      );
      defList.appendChild(row);
    }

    const nocheck = document.getElementById("nocheck-list");
    nocheck.replaceChildren();
    for (const item of state.data.nocheck_spot_checks) {
      const row = el("div", "nocheck-row");
      row.appendChild(el("span", "nocheck-repo", item.name));
      row.appendChild(
        el("span", "nocheck-rss", `${item.k_wall_s.toFixed(4)}s / ${item.k_rss_mb.toFixed(1)}M`)
      );
      row.appendChild(
        el("span", "nocheck-wall", `${item.ratio.toFixed(3)}x (${item.rss_ratio.toFixed(3)}x RSS)`)
      );
      nocheck.appendChild(row);
    }
  }

  function getMatrixRowMetrics(p) {
    if (state.matrixMode === "default" && p.default_cmp) {
      const kd = p.kestrel.default || p.kestrel.fast;
      return {
        kWall: p.default_cmp.k_wall_s,
        rWall: p.default_cmp.r_wall_s,
        kRss: p.default_cmp.k_rss_mb,
        rRss: p.default_cmp.r_rss_mb,
        kCheck: kd.check_s,
        errors: kd.errors,
      };
    }
    if (state.matrixMode === "single" && p.single_cmp) {
      const ks = p.kestrel.single || p.kestrel.fast;
      return {
        kWall: p.single_cmp.k_wall_s,
        rWall: p.single_cmp.r_wall_s,
        kRss: p.single_cmp.k_rss_mb,
        rRss: p.single_cmp.r_rss_mb,
        kCheck: ks.check_s,
        errors: ks.errors,
      };
    }
    const k = p.kestrel.fast;
    const rattle = p.competitors["ts-rattle"];
    return {
      kWall: k.wall_s,
      rWall: rattle.wall_s,
      kRss: k.rss_mb,
      rRss: rattle.rss_mb,
      kCheck: k.check_s,
      errors: k.errors,
    };
  }

  function getSortValue(proj, key) {
    const mw = getMatrixRowMetrics(proj);
    switch (key) {
      case "name": return proj.name;
      case "files": return proj.files;
      case "lines": return proj.lines;
      case "k_wall": return mw.kWall;
      case "rattle_wall": return mw.rWall;
      case "kr_ratio": return mw.rWall ? mw.kWall / mw.rWall : 9999;
      case "k_rss": return mw.kRss;
      case "r_rss": return mw.rRss;
      case "k_check": return mw.kCheck ?? 9999;
      case "bun_wall": return proj.competitors["bun-1.5.0"]?.wall_s ?? 9999;
      case "tsc_wall": return proj.competitors["tsc-7.1.2"]?.wall_s ?? 9999;
      case "tsgo_wall": {
        const c = proj.competitors["tsgo"];
        return !c || c.timeout ? 9999 : c.wall_s;
      }
      case "errors": return mw.errors;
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
      const bun = p.competitors["bun-1.5.0"];
      const tsc = p.competitors["tsc-7.1.2"];
      const tsgo = p.competitors["tsgo"];
      const mw = getMatrixRowMetrics(p);
      const kr = mw.kWall / mw.rWall;

      const tr = el("tr");
      tr.appendChild(el("td", "repo-cell", p.name));
      tr.appendChild(el("td", "num", fmtInt(p.files)));
      tr.appendChild(el("td", "num", fmtInt(p.lines)));
      const isTie = Math.abs(kr - 1.0) < 0.0005;
      const isWin = kr < 1.0 && !isTie;
      tr.appendChild(el("td", "num" + (isWin ? " cell-win" : ""), `${mw.kWall.toFixed(4)}s`));
      tr.appendChild(el("td", "num", `${mw.rWall.toFixed(4)}s`));
      tr.appendChild(
        el(
          "td",
          "num" + (isWin ? " cell-win" : ""),
          `${kr.toFixed(3)}x` + (isWin ? " WIN" : isTie ? " TIE" : "")
        )
      );

      const rssWin = mw.kRss < mw.rRss;
      tr.appendChild(el("td", "num" + (rssWin ? " cell-win" : ""), `${mw.kRss.toFixed(1)}M`));
      tr.appendChild(el("td", "num", `${mw.rRss.toFixed(1)}M`));
      tr.appendChild(el("td", "num", mw.kCheck !== null && mw.kCheck !== undefined ? `${mw.kCheck.toFixed(3)}s` : "n/a"));

      const fasterBun = bun && mw.kWall < bun.wall_s;
      const bunTxt = bun ? `${bun.wall_s.toFixed(4)}s${bun.rc !== 0 ? "*" : ""}` : "n/a";
      tr.appendChild(el("td", "num" + (fasterBun ? " cell-win" : ""), bunTxt));

      const fasterTsc = tsc && !tsc.timeout && mw.kWall < tsc.wall_s;
      tr.appendChild(el("td", "num" + (fasterTsc ? " cell-win" : ""), tsc ? `${tsc.wall_s.toFixed(2)}s` : "n/a"));

      const tsgoCell = el(
        "td",
        "num" + (tsgo?.timeout ? " cell-timeout" : ""),
        tsgo?.timeout ? "TIMEOUT" : tsgo ? `${tsgo.wall_s.toFixed(2)}s` : "n/a"
      );
      tr.appendChild(tsgoCell);

      tr.appendChild(el("td", "num" + (mw.errors === 0 ? " cell-win" : ""), fmtInt(mw.errors)));
      tbody.appendChild(tr);
    }
  }

  function renderArchitectureAndVerification() {
    const v = state.data.verification;
    const vGrid = document.getElementById("verify-grid");
    vGrid.replaceChildren();

    const s = state.data.summary;
    const cards = [
      {
        label: "500-case TS corpus",
        val: `${v.oracle_same} / ${v.oracle_total}`,
        sub: `${v.oracle_pct.toFixed(1)}% vs ts-rust (${v.oracle_ts712_same}/${v.oracle_total}, ${v.oracle_ts712_pct.toFixed(1)}% vs tsc 7.1.2, +1 fixed) | ${v.oracle_crash} crashes | ${v.oracle_timeouts} timeouts`,
      },
      {
        label: "--fast --noCheck",
        val: `${s.nocheck_wins_spot} / ${s.nocheck_total_spot} WIN`,
        sub: `0.517x wall (1.93x faster) | 0.410x CPU | ${s.nocheck_geomean_kr_rss.toFixed(3)}x RSS (2.40x less RAM)`,
      },
      {
        label: "ASan+UBSan checks",
        val: `${v.asan_hits} hits (${v.asan_checks}/${v.asan_checks})`,
        sub: "No jemalloc; all 12 pass on default 8 MiB stack (incl. vscode, sentry, t3-server, t3-web, t3-mobile, excalidraw, zod)",
      },
      {
        label: "TS2859 & PGO",
        val: "0 / 38 t3-web · 11 / 11 PGO",
        sub: "t3-web parallel TS2859 resolved (0/48 incl. ST); sentry TS2859=41 parity; PGO 0.931x vs standard ThinLTO",
      },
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
      fill.style.width = `${Math.min(100, Math.max(25, Math.abs(item.delta_pct) * 9))}%`;
      track.appendChild(fill);
      li.appendChild(track);
      li.appendChild(el("span", "mini-delta", `${item.delta_pct.toFixed(1)}% (${item.factor})`));
      spList.appendChild(li);
    }

    const roadmap = document.getElementById("roadmap-list");
    roadmap.replaceChildren();
    for (const p of state.data.optimization_roadmap) {
      const li = el("li");
      li.appendChild(el("strong", "", `${p.area}: `));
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
      grid.appendChild(
        el("p", "pane-note", "All 11/11 reported upstream vlang/v issues and 2 direct PRs have landed in V 0.5.3 f6e6698.")
      );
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
