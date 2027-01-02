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
        "Verified 33-cell matrix at 5f3b7f3 (v0.7.17-preview.1), compiled with V 0.5.3 f6e6698, clang 23.1.7, disjoint 7-repo PGO + Clang ThinLTO, -gc none + jemalloc. 1 warmup + 3 counterbalanced rounds via os.wait4 on AMD Ryzen 9 5900X (shared-host load1 range 0.96..7.23, med 2.43; extra checks 2.09 -> 2.66; head-to-head 2.66 -> 1.57). Transparency notes: one spiked cell was rerun once (initial vscode --fast spread K=9.4% R=39.0%, K=[2.228, 2.4454, 2.3165]s, R=[2.9103, 2.087, 2.1091]s, load1=[3.8, 4.3, 4.84]/[3.26, 3.8, 4.3]; rerun 2.4625s vs 2.2181s, 1.110x at load1 med 5.98), while direct head-to-head vs v0.7.16-preview.1 won 15/15 core cells on wall & CPU (-10.63% --fast, -7.08% default, -3.01% ST; vscode --fast -11.20% wall / -5.61% CPU at load1 3.41). t3-web parallel TS2859 is resolved (0/38 recorded parallel runs); sentry keeps TS2859=41 parity across all 3 modes. -66 false-positive diagnostics resolved across the 11 repos. Results vs ts-rattle: default 8/11 wall (0.886x), 10/11 CPU (0.753x) & 9/11 RSS (0.804x); --fast 4/11 wall (trpc-server 0.886x, typeorm 0.983x, playwright 0.986x, sentry 0.804x; 1.130x geomean), 8/11 CPU (0.885x) & 5/11 RSS (0.991x); --singleThreaded 8/11 wall (0.950x), 9/11 CPU (0.953x) & 8/11 RSS (0.940x). vs Bun 1.5.0 (default): 6/11 wall (0.826x), 11/11 CPU (0.430x). vs tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap): 8/8 default (0.286x wall, 3.49x faster, 0.490x RSS) & 8/8 --singleThreaded (0.349x wall, 2.87x faster, 0.556x RSS). --fast --noCheck wins 11/11 (0.522x wall, 0.418x CPU, 0.421x RSS). PGO beats standard ThinLTO 11/11 (0.921x).",
    },
    rss_mb: {
      unit: "MiB",
      title: "OS Peak RSS (MiB)",
      caveat:
        "Peak RSS measured via os.wait4 alongside live ts-rattle (7.2.0-dev.20261208.1), Bun 1.5.0, and tsc 7.1.2 (8 smaller repos inside 2.5 GiB cap) on the same Linux x86_64 host. Kestrel wins Peak RSS vs ts-rattle on 11/11 repos in --fast --noCheck (0.421x geomean, 2.38x less RAM), 9/11 in default (0.804x geomean), 8/11 in --singleThreaded (0.940x geomean; head-to-head sentry -26.1 MiB, vscode -17.2 MiB, t3-server -13.2 MiB), and 5/11 in --fast (0.991x geomean, incl. t3-mobile 490.5 vs 510.6 MiB, t3-web 670.7 vs 739.1 MiB, t3-server 992.1 vs 1,112.5 MiB, sentry 1,171.8 vs 1,600.3 MiB, vscode 1,733.0 vs 2,469.9 MiB, -736.9 MiB). vs tsc 7.1.2 on 8 smaller repos: 8/8 default (0.490x RSS) & 8/8 ST (0.556x RSS). Historical reference tools without Peak RSS fall back to reported heap.",
    },
    check_s: {
      unit: "s",
      title: "Type-Check Phase (--fast, seconds)",
      caveat:
        "Type-check phase duration reported by --extendedDiagnostics in --fast mode (separate diagnostic invocation). Kestrel beats ts-rattle Check on 4/11 repos: typeorm (0.100s vs 0.116s), playwright (0.123s vs 0.130s), sentry (0.724s vs 1.086s), and vscode (1.245s vs 1.735s), and is within 1ms on trpc-server (0.033s vs 0.032s). t3-server (1.259s vs 0.777s), excalidraw (0.191s vs 0.132s), and t3-web (0.482s vs 0.420s) remain active optimization targets.",
    },
    types: {
      unit: "Types",
      title: "Types Created (--fast, --extendedDiagnostics)",
      caveat:
        "Unique type records created during --fast checking. Kestrel allocates fewer types than ts-rattle on 8/11 repos (all except t3-shared 193.0K vs 191.0K, typeorm 225.1K vs 175.8K, and t3-server 1.59M vs 1.41M), including vscode (2.01M vs 2.88M), sentry (1.10M vs 1.91M), t3-web (618.8K vs 742.8K), t3-mobile (433.7K vs 538.7K), playwright (223.8K vs 351.4K), excalidraw (162.8K vs 210.9K), t3-client-runtime (309.3K vs 326.4K), and trpc-server (48.1K vs 73.0K).",
    },
    instantiations: {
      unit: "Inst",
      title: "Type Instantiations (--fast, --extendedDiagnostics)",
      caveat:
        "Generic type instantiations recorded during --fast checking. Kestrel records fewer instantiations than ts-rattle on 10/11 repos (all except typeorm 355.4K vs 313.8K), including sentry (1.19M vs 5.85M), vscode (1.50M vs 3.66M), t3-server (2.90M vs 10.12M), t3-web (1.02M vs 4.33M), t3-mobile (875.9K vs 3.30M), and t3-client-runtime (711.2K vs 2.88M).",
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
        defTitle.textContent = "--singleThreaded Mode vs ts-rattle (8/11 Wall, 8/11 RSS)";
        defNote.textContent =
          "0.950x geomean wall, 0.953x CPU (9/11) & 0.940x geomean RSS vs ts-rattle. Wall wins: sentry (0.742x), playwright (0.841x), trpc-server (0.854x), typeorm (0.866x), excalidraw (0.923x), t3-mobile (0.926x), vscode (0.945x), t3-shared (0.970x). vs tsc 7.1.2 (8 smaller repos): 8/8 wins (0.349x wall, 0.556x RSS).";
      } else {
        defTitle.textContent = "Default CLI Mode vs ts-rattle (8/11 Wall, 9/11 RSS)";
        defNote.textContent =
          "0.886x geomean wall, 0.753x CPU (10/11) & 0.804x geomean Peak RSS vs ts-rattle. Wall wins: sentry (0.615x), t3-client-runtime (0.640x), t3-shared (0.745x), t3-mobile (0.793x), playwright (0.843x), trpc-server (0.938x), t3-server (0.984x), typeorm (0.993x). vs Bun 1.5.0: 6/11 wall (0.826x), 11/11 CPU (0.430x). vs tsc 7.1.2 (8 smaller repos): 8/8 (0.286x wall, 0.490x RSS).";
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
        label: "500-case conformance",
        val: `${v.oracle_same} / ${v.oracle_total}`,
        sub: `${v.oracle_pct.toFixed(1)}% vs ts-rust (${v.oracle_ts712_same}/${v.oracle_total}, ${v.oracle_ts712_pct.toFixed(1)}% vs tsc 7.1.2) | ${v.oracle_crash} crashes | ${v.oracle_timeouts} timeouts`,
      },
      {
        label: "--fast --noCheck",
        val: `${s.nocheck_wins_spot} / ${s.nocheck_total_spot} WIN`,
        sub: `${s.nocheck_geomean_kr_wall.toFixed(3)}x wall (1.91x faster) | ${s.nocheck_geomean_kr_rss.toFixed(3)}x RSS (2.38x less RAM)`,
      },
      {
        label: "ASan+UBSan checks",
        val: `${v.asan_hits} hits (${v.asan_checks}/${v.asan_checks})`,
        sub: "No jemalloc; all 9 pass on default 8 MiB stack (incl. vscode, sentry, t3-server, t3-web, excalidraw)",
      },
      {
        label: "TS2859 & PGO",
        val: "0 / 38 t3-web · 11 / 11 PGO",
        sub: "t3-web parallel TS2859 resolved; sentry TS2859=41 parity; PGO 0.921x vs standard ThinLTO",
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
