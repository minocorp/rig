# HCI and usability evidence for design choices in a many-tool, many-shortcut desktop utility (as of 2026-12-23)

Reading status legend: [FULL] = I read the paper/page text; [ABS] = abstract or search-engine summary only; [SNIP] = seen only in a search snippet (treat as unverified); [MEM] = from my background knowledge, not opened this session (placed in Gaps, no claim relied on).
Note: several WebFetch/WebSearch results are summaries produced by a small model, not raw text; where I extracted PDF text myself (Skillometers, KeyMap, Wijesekera 2017) I mark [FULL].

## 1. Keyboard shortcut discoverability (hold-to-reveal overlays, cheat sheets, on-screen cues)

### Takeaway
Rehearsal-style cues (hold a modifier to overlay shortcuts on the real controls, ExposeHK; a keyboard-shaped map, KeyMap; a progress/benefit meter, Skillometers) raise shortcut use in lab/crowd studies by large margins, and KeyMap beat ExposeHK on recall. Evidence is short-horizon (minutes to 24 h), uses small command sets (about 13 commands) and mostly student or crowd samples, so long-term adoption in a real utility is unproven. Evidence on passive cheat-sheet windows and tooltips alone is thin in what I opened.

### Cited Findings
- ExposeHK (CHI 2013, Malacria, Bailly, Harrison, Cockburn, Gutwin): holding a modifier shows each command's hotkey on its own control; three studies (toolbar, menus, ribbon) found more hotkey use, faster tasks vs pointing, and strong preference vs other hotkey-learning techniques. [ABS via search summary; sample sizes not retrieved; HAL page blocked by bot protection] — [HAL](https://hal.archives-ouvertes.fr/hal-01894253), [DOI](https://doi.org/10.1145/2470654.2470735)
- A press-release figure of "four times more shortcut use" after a few minutes of sampling is attributed to ExposeHK but comes from a news release, not the paper. [SNIP] — [phys.org](https://phys.org/news/2013-09-users-keyboard-shortcuts-minimal-effort.pdf)
- KeyMap (CHI 2020, Lewis, d'Eon, Cockburn, Vogel): crowdsourced (Mechanical Turk) experiment, 118 recruited, 98 after filtering, 49 per technique, protocol extended from ExposeHK's 13-command study with 6 blocks plus recall tests. Median recall 10 (KeyMap) vs 9 (ExposeHK), Mann-Whitney U=354, p<0.05, eta^2=0.37; 24 h later median 10 vs 5.5, U=903.5, p<0.05, eta^2=0.40 (about 4.5 more shortcuts). Only 28 of 49 ExposeHK vs 37 of 49 KeyMap participants returned for the follow-up (p=.087). Incidental learning of never-practised commands: 7.8% correct (KeyMap) vs 2.4% (ExposeHK). [FULL] — [paper PDF](https://gregdeon.com/files/lewis-2020-CHI-keymap.pdf)
- KeyMap paper's framing: most users have a small shortcut vocabulary (copy/paste-type commands) and shortcuts are normally hidden in tooltips, menus or help screens, which makes them hard to find. [FULL, but it is the authors' framing citing earlier work] — same PDF
- Skillometers (UIST 2013, Malacria, Scarr, Cockburn, Gutwin, Grossman): a small on-screen widget showing time-saving potential and hotkey bindings. Between-subjects, 24 participants (university students), 10 repetitions. Mean hotkey use 50% vs 28% control (F(1,22)=4.52, p<0.05); by repetition 10, 80% vs 42%. No significant overall speed improvement (p=0.6), because toolbar selections got slower with the widget (5.8 s vs 4.2 s), which the authors attribute to extra cognitive load from learning hotkeys. Hotkeys were much faster than toolbar/menu (3.3 s vs 5.2 s and 7.7 s). [FULL] — [paper PDF](https://research.autodesk.com/app/uploads/2023/03/skillometers-reflective-widgets-that.pdf_reco6nF5Pb4FQHd2x.pdf)
- Same paper cites earlier work (Tak et al.) that some people do not use hotkeys they know because they believe toolbar buttons are faster; users' perception of the faster modality is unreliable. [FULL, secondhand] — same PDF
- Blur (CHI 2011, Canterbury/Saskatchewan group) is reported to ease transition from GUI to expert (hotkey/command) interfaces better than standard shortcut keys; I did not confirm authorship or numbers. [SNIP] — [paper](https://csse.canterbury.ac.nz/andrew.cockburn/papers/blur.pdf)

### Inferences
- A hold-modifier overlay (ExposeHK-like) is the best-supported pattern for a menu-bar/panel utility with many shortcuts, but its benefit comes from rehearsal on the controls people already click. An overlay shown on a separate window that does not sit on the control may not transfer.
- Expect gains in how many shortcuts people use, not necessarily in task speed (Skillometers showed no net speed gain in 10 repetitions).
- Lab command sets of 13 cannot tell us how many shortcuts people will learn among a utility's dozens; only the "small vocabulary" claim is supported, with no number I could verify.

### Gaps
- Number of shortcuts typical users know: no figure verified this session (Grossman/Lafreniere-style field logs were not retrieved).
- Evidence on CheatSheet (macOS Cmd-hold app), IconHK and passive cheat sheets specifically: not found.
- ExposeHK sample sizes and effect sizes: paper full text not retrieved.
- All studies short-term (max 24 h) and WEIRD/crowd or student samples; no study of an always-installed utility over weeks.

## 2. Command search / command palettes

### Takeaway
I found no controlled study of the command-palette pattern as shipped in modern tools. What exists is practitioner material (vendor blogs) and research systems on command search (CommandSpace). Treat palette benefits as plausible but unproven by direct evidence.

### Cited Findings
- Practitioner sources (not research): the main challenge is that users do not know the palette exists; slow or inaccurate search makes users abandon it; palette should be reachable from anywhere with one shortcut. [SNIP, vendor/design-library blogs] — [CommandBar](https://helphub.commandbar.com/blog/command-palette-past-present-and-future), [Outdraw](https://outdraw-academy.gitbook.io/ux-patterns/command-palette), [Superhuman](https://blog.superhuman.com/how-to-build-a-remarkable-command-palette/)
- CommandSpace (UIST 2014, Adar, Dontcheva, Laput) models mapping between task descriptions and feature names in Photoshop to support natural-language command search; it demonstrates feasibility; I did not retrieve user-study results. [ABS/SNIP] — [Adobe Research](https://research.adobe.com/publication/commandspace-modeling-the-relationships-between-tasks-descriptions-and-features-authors)
- CommandMaps (Scarr et al., CHI 2014, "usability in realistic tasks") exists as a spatial alternative to ribbon/menu selection; results not retrieved. [SNIP] — [dblp](https://dblp.org/rec/conf/chi/ScarrCGBC14.html)

### Inferences
- A palette searches by name, so it helps people who already know roughly what a command is called; it does not by itself solve discovering what exists (the vocabulary problem). Alias/synonym search is the likely lever (CommandSpace motivation).

### Gaps
- No peer-reviewed evaluation of command palettes versus menus for recall/discovery found; no data on who benefits (novice vs expert). Needs a dedicated search (CHI/UIST "command search", "search-based interfaces", Matejka "CommunityCommands/Ambient Help").

## 3. First-run tutorials and onboarding

### Takeaway
Only thin, practitioner-level evidence retrieved: NN/g reports tutorials did not improve task performance and recommends contextual, in-use hints and interactive learn-by-doing for complex apps. Strength: low to moderate (small qualitative studies, details not published in the page).

### Cited Findings
- NN/g: its research on deck-of-cards tutorials found they did not improve task performance; recommends tips in context, feature highlights when a feature becomes usable, error messages as teachable moments, interactive walkthroughs for complex apps, and testing whether users struggle at all before adding onboarding. No skip rates or sample sizes given. [FULL page, evidence unreported] — [NN/g Mobile App Onboarding](https://www.nngroup.com/articles/mobile-app-onboarding/)
- The same article asserts lengthy promotional onboarding "will likely be skipped" without data. [FULL, assertion not evidence]

### Inferences
- Mobile-app focus: transfer to a desktop utility opened deliberately by a motivated user is uncertain; but the contextual-help recommendation is consistent with the rehearsal-in-place approach of ExposeHK (section 1).

### Gaps
- Retention effects of onboarding (A/B data), skip rates, task-based vs feature-list tours, minimal-manual/active-user-paradox literature (Carroll and Rosson): not retrieved (MEM only, not relied on).

## 4. Permission requests (timing, context, explanation)

### Takeaway
Context matters more than any one-time prompt; explanations raise grant rates regardless of content (online survey), and a first-use prompt matches users' later wishes only about 84% of the time. All evidence is mobile; macOS TCC prompts (Accessibility, Screen Recording) are different (system-owned dialogs, app cannot edit text, can open pane).

### Cited Findings
- Wijesekera et al. (Oakland/S&P 2017): 131-participant longitudinal field study on Android (203 installed; six weeks, 2016). 4,224 prompts; participants wanted to deny 60.01% of requests. Ask-on-first-use (AOFU) agreed with participants' later wishes 84% of the time; ask-on-install only 25%. Their context-aware classifier reached 96.8% (about 4x lower error than AOFU). 53% of participants were "defaulters" (same answer regardless of context), 47% "contextuals". [FULL] — [paper](https://www.ieee-security.org/TC/SP2017/papers/278.pdf)
- Wijesekera et al. (USENIX Security 2015, 27M permission-use events): at least 80% of participants would have blocked at least one request; about a third of requests judged inappropriate; app visibility and request frequency are key factors. [ABS/SNIP] — [paper](https://www.usenix.org/conference/usenixsecurity15/technical-sessions/presentation/wijesekera)
- Tan et al. (CHI 2014): online experiment with 772 smartphone users; permission approval rose by about 12% when a developer purpose string was shown, and wording had no observable effect on approval, even when uninformative. It measures stated willingness, not field behaviour. A later NDSS 2025 paper reportedly finds wording does matter. [SNIP via search summary] — [CHI'14 paper](https://blues.cs.berkeley.edu/wp-content/uploads/2014/07/p91-tan.pdf), [NDSS 2025](https://ndss-symposium.org/wp-content/uploads/2025-544-paper.pdf)
- Felt et al. (SOUPS 2012): in install-time permission warnings 17% of participants paid attention in both the survey and lab study; only 3% of the 308-ish survey respondents (exact N not retrieved) answered all comprehension questions correctly; 24% of lab participants showed competent understanding. [SNIP] — [paper](https://www2.eecs.berkeley.edu/Pubs/TechRpts/2012/EECS-2012-26.html)

### Inferences
- Prompt at the moment the feature is first used (not at launch) with a plain explanation of what breaks without it; do not rely on explanation wording alone to raise grants (and a higher grant rate is not the same as a better informed one: Tan's result suggests explanations can raise approvals without informing).
- Transfer limits: Android/iOS runtime permission studies concern per-app, per-resource grants with revocation; macOS Accessibility/Screen Recording are all-or-nothing, set in System Settings, and need relaunch. No study found on that flow.

### Gaps
- No desktop (macOS) permission-flow study found. Exact grant-rate differences for pre-prompt "priming" screens: not retrieved.

## 5. Error and success messages: toasts vs persistent messages; timing; accessibility

### Takeaway
There is no strong empirical study on optimal toast duration in what I retrieved. WCAG gives the normative rules: auto-dismissing toasts are allowed under 2.2.1 only if the same information is available another way; 4.1.3 requires status messages be programmatically exposed without taking focus. Expert opinion on toasts is split.

### Cited Findings
- WCAG 2.2 SC 2.2.1 Timing Adjustable (Level A): time limits must be turnable off, adjustable (at least 10x), or extendable (warning plus at least 20 s, extend at least 10 times), unless real-time, essential, or over 20 h. W3C's own example: a new-mail toast that vanishes after 5 seconds is acceptable because the inbox shows the mail; if users have no other way to get that information, the criterion applies. [FULL] — [Understanding 2.2.1](https://www.w3.org/WAI/WCAG22/Understanding/timing-adjustable.html)
- WCAG 2.2 SC 4.1.3 Status Messages (Level AA): status messages must be programmatically determinable by role/property so assistive tech announces them without moving focus. The page gives no minimum display duration. [FULL] — [Understanding 4.1.3](https://www.w3.org/WAI/WCAG22/Understanding/status-messages.html)
- Practitioner debate: Roselli argues most real toasts fail audits; Primer advises a way to keep the toast until dismissed; W3C WAI mailing-list participants disagree on whether non-actionable toasts violate 2.2.1 and whether they may contain focusable controls. [SNIP, opinion] — [Roselli](https://adrianroselli.com/2020/01/defining-toast-messages.html), [Primer](https://primer.style/accessibility/toasts/), [WAI list thread](https://lists.w3.org/Archives/Public/w3c-wai-ig/2025AprJun/0085.html)
- NN/g on dialogs: errors that can be fixed in context should appear beside the content, not in a modal; interruption has a cost and repeated nonessential interruptions train users to ignore them; no quantitative data. [FULL page, qualitative] — [NN/g modal dialogs](https://www.nngroup.com/articles/modal-nonmodal-dialog/)

### Inferences
- For a macOS utility: success confirmations can be transient if the result is also visible elsewhere (e.g., the changed window); errors that need action should persist until dismissed, plus be exposed to VoiceOver (NSAccessibility announcements). WCAG is a web standard; Apple's HIG is the native analogue but I did not retrieve it.

### Gaps
- Empirical reading-time thresholds for toasts (the common "about 5 seconds" or "words per second" rules) not sourced; no controlled study on toasts versus persistent messages found.

## 6. Undo versus confirmation dialogs

### Takeaway
Only reasoning, no empirical comparison, was retrieved. Habituation research shows repeated dialogs get dismissed automatically.

### Cited Findings
- NN/g: confirmation is justified for irreversible or work-losing actions; reversible actions need less interruption; overuse trains users to ignore dialogs. No data. [FULL, qualitative] — [NN/g](https://www.nngroup.com/articles/modal-nonmodal-dialog/)
- Brustoloni and Villamarín-Salomón (SOUPS 2007): polymorphic/audited dialogs (varying form, delayed inputs) led untrained users to accept fewer unjustified risks than a baseline dialog; fMRI/longitudinal work by Vance/Anderson et al. (CHI 2015) reports polymorphic warnings resist habituation. Security-warning domain. [ABS via search summary] — [SOUPS 2007](https://cups.cs.cmu.edu/soups/2007/proceedings/p76_brustoloni.pdf)

### Inferences
- Habituation implies that a confirmation on a frequent, low-cost action will be clicked through; undo is better for reversible actions (a point also made by Raskin, MEM). For an uninstaller-type tool with truly irreversible deletion, confirmation (or moving to Trash, which is undo) is the defensible choice.

### Gaps
- No controlled undo-vs-confirm comparison found (Raskin's "The Humane Interface" and Cooper's "About Face" are MEM, not opened).

## 7. Repeated-press cycling and modes

### Takeaway
Classic evidence says mode errors come from invisible state and are reduced when the mode is held by the user (kinesthetic) or visibly indicated. Cycling the same key through different results is a hidden-state design; I found no direct study of repeat-press cycling (as in window snapping), so the risk is inferred.

### Cited Findings
- Sellen, Kurtenbach, Buxton (1992, Human-Computer Interaction 7(2)): in text-editing experiments, both visual and kinesthetic feedback reduced mode errors; kinesthetic (user holding the mode, e.g. foot pedal) was better at preventing errors and lowering cognitive load than latching, system-maintained modes. [ABS via search summary] — [Buxton page](https://billbuxton.com/ModeErrors.html), [Autodesk PDF](https://research.autodesk.com/app/uploads/2023/03/the-prevention-of-mode.pdf_recnGhCKDmVQoUNXq.pdf)

### Inferences
- Hold-to-activate (quasimode) switchers such as hold-modifier plus tap are consistent with this evidence; cycling that depends on the last-pressed state is invisible state and should show on-screen which result comes next and allow a deterministic way back.
- Transfer limit: the experiments were text editing (1990s) with small samples.

### Gaps
- No study of repeat-key cycling (snap-to-half/third/two-thirds) found; Raskin on modes/quasimodes is MEM only.

## 8. Feature-rich suites, feature fatigue, progressive disclosure, hiding vs removing, change aversion

### Takeaway
Feature fatigue is real in a purchase-versus-use pattern, but the evidence is from consumer gadgets. For hiding features, adaptive menus research shows trade-offs (speed gains only when predictions are accurate, lost awareness of hidden features). Change aversion and progressive disclosure sources were not retrieved.

### Cited Findings
- Thompson, Hamilton, Rust, "Feature Fatigue" (Journal of Marketing Research 42(4), 2005, 431-442): three studies; before use people weight capability more, after use weight usability more. Press release figures: 66% chose the most-featured model when choosing from features alone, but after using virtual models 56% preferred a simpler one. Sample sizes and tests not retrieved. [ABS/SNIP; press release] — [Univ. Maryland summary](https://www.rhsmith.umd.edu/news/feature-fatigue-research-proves-simpler-products-are-better-manufacturers-advised-lose-extra), [citation](https://acawiki.org/Feature_Fatigue:_When_Product_Capabilities_Become_Too_Much_of_a_Good_Thing)
- Findlater and McGrenere (2004): 27 participants, split menus; a static split menu was significantly faster than an adaptive one; adaptive menus can impair performance and satisfaction; users tended to prefer adaptable (user-controlled) personalisation. [ABS/SNIP] — [paper](https://www.cs.ubc.ca/labs/edapt/papers/findlater2004.pdf)
- Findlater et al. (2009, ephemeral adaptation, 48 users): ephemeral adaptive menus were faster than static ones when prediction accuracy was high and not significantly slower when low; adaptive highlighting showed no speed gain even at high accuracy. [SNIP] — [paper](https://www.cs.ubc.ca/labs/edapt/papers/findlater2009.pdf)
- UBC related work: personalisation that surfaces task-relevant features can reduce awareness of the full feature set (recognition of unused features, performance on new tasks). [SNIP] — [thesis](https://faculty.washington.edu/leahkf/pubs/msc-thesis.pdf)

### Inferences
- Do not auto-hide tools based on predicted use; user-controlled enable/disable plus search keeps awareness. Inferred from the adaptive-menu literature (small menus, lab tasks), not from suites.
- Feature fatigue applies to evaluating products as a whole; whether a user who already installed a utility experiences it is not tested.

### Gaps
- Change aversion when reorganising an existing UI (e.g., NN/g or Google's change-aversion work), progressive disclosure empirical support, and hide-vs-remove data: not retrieved. Suites with 10+ modules: no direct study.

## 9. Settings organisation: tabs versus sidebar; search in settings

### Takeaway
I found no empirical study comparing tabs with sidebar navigation, or measuring settings search. No claims made.

### Cited Findings
- None retrieved.

### Inferences
- None supported by evidence; note that tab/sidebar choice is largely driven by number of sections and platform convention (macOS System Settings uses a sidebar), which is practitioner knowledge, not cited here.

### Gaps
- Entire question: needs search of NN/g (navigation, "settings") and Apple HIG, plus any CHI paper on preference-dialog search.

## 10. Validating a redesign without usage data (one developer)

### Takeaway
Small-sample qualitative tests are cheap and find many problems but cannot estimate frequencies; inspection methods suffer a large evaluator effect, so one evaluator misses much. LLM evaluators are useful only as a supplement: one study found GPT-4o recovered about a fifth of expert-found issues, with false positives and unstable severity.

### Cited Findings
- NN/g (Nielsen): five users per group is the best cost/benefit for qualitative tests (use 3-4 per group when groups overlap); at least 20 users for quantitative studies; at least 15 per group for card sorting. NN/g states this applies to apps as well as sites. [FULL page, summarized] — [How Many Test Users](https://www.nngroup.com/articles/how-many-test-users/)
- Nielsen and Landauer (INTERCHI 1993): problem discovery is modelled as a Poisson process fit across 11 studies; the average per-participant detection probability varies widely among studies, so "N users find X%" is not general. The commonly quoted 85% for five users is a simplification. (The "31% per evaluator" figure I could not verify.) [ABS/SNIP] — [paper](https://course.ccs.neu.edu/is4800/ssl/nielsen93.pdf)
- Hertzum and Jacobsen (2001) review of 11 studies on cognitive walkthrough, heuristic evaluation and think-aloud: average agreement between any two evaluators ranged from 5% to 65%; no method consistently better; multiple evaluators needed. A 4-evaluator analysis (Jacobsen, Hertzum, John 1998) found only 20% of 93 problems were detected by all and 46% by only one. Hertzum et al. 2014 (19 professionals) found a substantial evaluator effect even for the most severe problems. [ABS via search summary] — [KU/Hertzum 2014](https://researchprofiles.ku.dk/en/publications/the-evaluator-effect-in-usability-studies-problem-detection-and-s/), [RUC 2001](https://forskning.ruc.dk/da/publications/the-evaluator-effect-a-chilling-fact-about-usability-evaluation-m/)
- LLM evaluators: Guerino et al. (INTERACT 2025, arXiv 2506.16345): only 21.2% of human-expert issues were also found by GPT-4o (27 new issues also reported); it was better on aesthetic/minimalist design and system/real-world match, weak on flexibility/efficiency heuristics; false positives attributed to hallucination. Study used screenshots of a web system and Nielsen's heuristics. [ABS, read via fetch summary] — [arXiv](https://arxiv.org/abs/2506.16345)
- VL/HCC 2025: GPT-4o applying Nielsen's heuristics to 30 websites, three runs each: issue-detection consistency average Cohen's kappa 0.50 (exact agreement 84%); severity exact agreement only 56%. [SNIP] — [arXiv 2506.16345 html listing / see search result](https://arxiv.org/html/2506.16345v1) (the kappa study's own URL was not isolated; verify before citing)
- "Synthetic heuristic evaluation" (arXiv 2507.02306): GPT-4 and Claude 3.5 Sonnet pipelines reportedly found 73-77% of issues vs 57-63% for five experienced human evaluators. Contrary to the 21.2% result; designs, baselines and models differ. [SNIP] — [arXiv](https://arxiv.org/html/2507.02306v1)
- Another study found LLMs can act as assistants but not outperform non-expert human inspectors (seven inspectors); a 2025 paper evaluates LLMs on code-level usability flaws. [SNIP] — [arXiv 2512.04262](https://arxiv.org/html/2512.04262v1)

### Inferences
- With one developer: run 5 target users (think-aloud, task-based) per distinct user group, a cognitive walkthrough per key flow (note: evaluator effect, so the developer alone will miss most issues and be biased), and use an LLM to generate candidate issues to be triaged by a human, not as a verdict. Tree testing (about 50 participants is the commonly cited size, MEM) and telemetry were not sourced.
- Opt-in telemetry cannot be validated here; self-selection bias is likely.

### Gaps
- Tree testing sample sizes and validity; cognitive walkthrough validity numbers; opt-in telemetry self-selection evidence; LLM-simulated users (persona agents) reliability: not retrieved. Most LLM studies tested web screenshots, not desktop utilities, and none used models released after mid-2025.
