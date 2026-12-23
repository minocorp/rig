# AI slop: definition, evidence, and observable signs (design docs/prose, UI, code/PRs)

Research date: 2026-12-23. Tags: [opened] = page fetched and read (WebFetch returns a model summary of the page, not raw text; some pages were truncated at 100k chars); [snippet] = seen only in a search-result summary, not opened.

## 1. Origin and definitions; shared properties

### Takeaway
No agreed formal definition exists. Practitioner definitions focus on practice (unwanted, unreviewed, pushed onto someone who did not ask); dictionary definitions focus on content (low quality, mass-produced by AI); the academic proposal (Kommers et al. 2026, via a secondary summary) is a prototype of superficial competence, asymmetric effort and mass producibility. A rubric should therefore test the reader's burden and verification, not AI provenance.

### Cited Findings
- Willison (May 2024) defines slop as unwanted AI content, shared unreviewed with people who did not ask; he compares it to spam and says not all AI content, and not all promotion, is slop. He credits a tweet by @deepfates for the term-of-art framing. His own rule: do not publish slop, because your name is attached. [opened] — [Willison](https://simonwillison.net/2024/May/8/slop/)
- Wikipedia: term arose around 2022-era image generators as in-group slang (4chan, Hacker News), popularised by Willison in May 2024; pejorative like "spam"; "lacking effort, quality, or meaning". Disputes: Kommers et al. (2026) say the term resists formal definition; curator D'Isa says it wrongly implies AI is inherently worse and that much human culture was always "slop"; Nadella asked people to stop using it in Jan 2026. [opened, first 100k chars of a long page; Macquarie/Oxford/Collins not mentioned there] — [Wikipedia AI slop](https://en.wikipedia.org/wiki/AI_slop)
- Merriam-Webster 2025 Word of the Year (announced 15 Dec 2025): "digital content of low quality that is produced usually in quantity by means of artificial intelligence"; older senses were soft mud, food waste, rubbish. The MW word-of-the-year page itself now shows the 2026 word (agency), so I could not open the slop entry; this comes from search summaries. [snippet] — [MW](https://www.merriam-webster.com/words-at-play/word-of-the-year/meta), [Fortune](https://fortune.com/2025/12/15/the-word-of-the-year-is-slop-merriam-webster-says/). Wikipedia also says the American Dialect Society chose slop for 2025 [opened].
- Philosophy/survey page (Mint Research) compares definitions: Willison (practice-centred), MW (content-centred), Kommers et al. 2026 (no necessary and sufficient conditions; three prototype properties: superficial competence, asymmetry of effort, mass producibility), Shaib et al. 2025 (measurement taxonomy). Shared core: fluent surface hiding shallow substance, cheap production, volume. Disagreement: is the wrong in the content or in the unsolicited, unreviewed imposition? Doctorow: unreviewed output shifts evaluation labour to the recipient. Dissent: slop is a recurring feature of media history. The page is a secondary synthesis by one author, not peer review. [opened] — [Mint Research](https://mintresearch.org/reports/ai-slop/)
- BetterUp/Stanford define "workslop" as AI content that looks good but lacks substance, leaving colleagues to do the thinking and cleanup (examples: slick slides, long reports, code without context). [opened] — [BetterUp](https://www.betterup.com/workslop)
- Stenberg (curl) separates "AI slop" from "human slop": low-quality reports that look plausible; he cannot always tell which is which, which supports judging output not provenance. [opened] — [Stenberg](https://daniel.haxx.se/blog/2025/07/14/death-by-a-thousand-slops/)

### Inferences
- Properties common to nearly all definitions: (1) low substance behind a competent surface, (2) producer effort far below reviewer effort, (3) unverified or unreviewed by the sender, (4) unwanted or generic. "Mass-produced" matters for feeds, less for a single design doc.
- The practice-centred definition makes the test "did a human verify and own it?", which is checkable on a document, mockup or diff.

### Gaps
- Macquarie and Oxford definitions not opened (the Mint summary only quotes Oxford second-hand via Shaib: "low-quality or inaccurate" LLM material). The Kommers et al. 2026 paper itself not opened.

## 2. Empirical work

### Takeaway
Evidence is thin and mostly vendor-sponsored or self-reported. The best measurement paper (Shaib et al.) shows humans disagree modestly and LLM judges fail to replicate human slop labels, so a rubric must be applied by humans with specific, checkable criteria.

### Cited Findings
- Shaib, Chakrabarty, Garcia-Olano, Wallace, "Measuring AI Slop in Text" (arXiv 2509.19163, Sept 2025): taxonomy from 19 expert survey responses; dimensions Information Utility (density, relevance), Information Quality (factuality, bias), Style Quality (repetition/templatedness, coherence, fluency, verbosity, word complexity, tone). Final annotation: 3 annotators, 213 news articles and 123 QA passages (about 150 articles and 100 MS MARCO responses as source). Humans labelled about 34% as slop; GPT-5, DeepSeek-V3, o3-mini agreed with humans at kappa near 0 and flagged only 3-8%. Relevance, density and tone were the strongest predictors. Limits: agreement modest (theme alpha 0.34-0.45; binary kappa -0.15 to 0.29), English only, two domains, small pool. [opened v2, last ~19k chars unread] — [arXiv](https://arxiv.org/html/2509.19163v2)
- BetterUp Labs + Stanford Social Media Lab workslop survey (HBR, Sept 2025): 1,150 US full-time desk workers; 40% say they received workslop in the past month; about 2 hours to resolve each incident; $186 per employee per month; $9M per year for a 10,000-person firm (extrapolation). [opened BetterUp page; the HBR page itself returned only a stub, so the HBR text was not read] — [BetterUp](https://www.betterup.com/workslop). A BetterUp blog gives n=1,004 instead of 1,150 and Fast Company cites about 15.4% of received work as workslop; those two came from search snippets, treat as unverified [snippet] — [search results via Fast Company](https://www.fastcompany.com/91410108/ai-si-creating-workslop)
- Criticism of workslop study (all snippet-level, Substack and press commentary): self-reported perceptions, recall bias, dollar figures extrapolated from subjective time, written up while the survey was still running, not peer reviewed, sponsor sells coaching. [snippet] — [Otter Substack](https://thomasotter.substack.com/p/workslop), [The Register](https://www.theregister.com/2025/09/26/ai_workslop_productivity/)
- METR RCT (July 2025): 16 experienced open-source developers, 246 tasks (avg 2.0 h) in their own repos, tasks randomised to AI allowed or not; with AI (mostly Cursor Pro with Claude 3.5/3.7) they took 19% longer, while they forecast a 24% speedup and afterwards still believed about 20% speedup. METR stresses it is an early-2025 snapshot in one setting. [snippet] — [METR](https://metr.org/blog/2025-07-10-early-2025-ai-experienced-os-dev-study/), [arXiv 2507.09089](https://arxiv.org/pdf/2507.09089)
- METR follow-up (24 Feb 2026): selection effects (developers refused to work without AI); estimates for original developers -18% (CI -38% to +9%) and new developers -4% (CI -15% to +9%) with sign convention to be checked; METR thinks developers were likely more sped up in early 2026 and calls the estimate a poor proxy; redesigning. [snippet] — [METR update](https://metr.org/blog/2026-02-24-uplift-update/)
- GitClear 2025 report: 211M changed lines (Jan 2020 to Dec 2024), duplicated 5+ line blocks up sharply (reported about 8x in 2024), 2024 first year where copy/pasted lines exceeded moved (refactored) lines. 2026 follow-up reports within-commit copy/paste +41%, block duplication +81%, 2-week churn +15%; a later report covers 623M changes. Caveats: GitClear sells analytics; commentary says its page does not show a direct comparison of assistant-written vs other lines; DORA reported a 3.4% quality improvement from AI adoption alongside lower delivery stability. [snippet] — [GitClear 2025](https://www.gitclear.com/ai_assistant_code_quality_2025_research), [GitClear 2026](https://www.gitclear.com/write_only_mode_ai_research), [DEV summary](https://thenewstack.io/ai-coding-duplication-rose/)
- CodeRabbit (17 Dec 2025): 470 open-source PRs (320 AI co-authored, 150 human-only); 10.83 vs 6.45 issues per PR (about 1.7x); about 1.4x critical, 1.7x major; readability issues over 3x, error-handling gaps about 2x, excessive I/O about 8x, security up to 2.74x; AI PRs had fewer spelling errors and testability issues. Limits: AI authorship inferred from signals, human label unverified, vendor sells AI review. [snippet] — [CodeRabbit](https://www.coderabbit.ai/blog/state-of-ai-vs-human-code-generation-report), [The Register](https://www.theregister.com/2025/12/17/ai_code_bugs/)
- DORA 2025: headline conclusion that AI is an amplifier of existing organisational strengths and weaknesses; the page I opened had no sample size or metrics. [opened, headline only] — [DORA](https://dora.dev/research/2025/dora-report/)
- curl: AI slop about 20% of 2025 security submissions; only about 5% of 2025 submissions were genuine vulnerabilities (early July 2025); curl's bounty has found 81 real vulnerabilities since 2019. [opened] — [Stenberg](https://daniel.haxx.se/blog/2025/07/14/death-by-a-thousand-slops/)
- No empirical study of AI-generated UI quality found (see section 3b); UI "tells" are practitioner observation only.

### Inferences
- The strongest design implication: cheap, mass-produced, plausible output whose verification cost falls on the reviewer (curl, workslop) is the harm; code studies are at best suggestive and conflict (CodeRabbit, GitClear vs DORA).

### Gaps
- Could not open HBR full text, METR page, GitClear, CodeRabbit directly (snippets only). No peer-reviewed study of AI-generated UI/UX found. No study validating that any "tell" list predicts slop.

## 3a. Observable signs: design documents and technical prose

### Takeaway
Reliable signs are about substance (density, relevance, unsupported claims, vague attribution, unverifiable specifics); stylistic word-level tells are weak, dated, and human writers produce them too.

### Cited Findings
- Wikipedia's "Signs of AI writing" (a volunteer field guide, not research): inflated significance language; trailing "-ing" clauses asserting unsupported analysis; vague attributions ("experts argue") with few real sources; vague connectors; formulaic "challenges" sections ending on optimism; copula avoidance ("serves as", "boasts"); "AI vocabulary" (delve, tapestry, underscore) which varies by model era; negative parallelisms; rule of three; Markdown, chatbot residue and edit summaries listed as the most common recent signs. [opened, first 100k of about 256k chars] — [Wikipedia](https://en.wikipedia.org/wiki/Wikipedia:Signs_of_AI_writing)
- Same page cautions: one or two vocabulary hits are coincidence, many together are a signal; list is descriptive and humans produce these patterns; fixing surface signs does not fix underlying verifiability problems; sections flagged as outdated; em-dash overuse is listed under historical indicators (2022 to Sept 2026) and there is an "ineffective indicators" section I could not read. [opened]
- Detectors (GPTZero, Pangram) have non-trivial error rates and are not sufficient grounds for deletion; a 2025 study found humans no better than chance at telling LLM from human text; expert annotators in a 2025 preprint did far better (90% correct, 3.3% false positives); a German-thesis study had 57%/64% recognition. [opened, as reported by the page] — [Wikipedia](https://en.wikipedia.org/wiki/Wikipedia:Signs_of_AI_writing)
- Shaib taxonomy gives checkable prose criteria: too little substance for the length (density), poor fit to the task (relevance), unsupported or hallucinated claims, templated structure, verbosity, odd tone. [opened] — [arXiv](https://arxiv.org/html/2509.19163v2)
- Ghostty asks authors to trim verbosity and noise AI adds to issues and discussions; LLVM requires PR descriptions to be human-written and RFCs to stand on human-written content. [opened] — [Ghostty](https://github.com/ghostty-org/ghostty/blob/main/AI_POLICY.md), [LLVM](https://llvm.org/docs/AIToolPolicy.html)

### Inferences
- Rubric items that hold up: every claim traceable to a source or the repo; concrete decisions with rejected alternatives; content that could not be pasted into a different product's doc unchanged (a UI-blog heuristic, see 3b); length proportional to content; named trade-offs rather than balanced boilerplate. Do not score em dashes, "delve", or a detector result.

### Gaps
- No controlled study of which prose signs predict reviewer-rated slop. Wikipedia's ineffective-indicators section unread.

## 3b. Observable signs: app UI and visual design

### Takeaway
Designer lists converge on defaults without authorial intent (purple/indigo gradients, Inter, three-icon-card rows, centred hero with badge), plus fabricated content. All sources are blogs; one explicitly says a checklist cannot determine quality and that cards and gradients are legitimate when purposeful. Web-centric lists transfer only partly to native macOS.

### Cited Findings
- 60-signs list (observational, no data): purple/blue/indigo gradients; same fonts (Inter, Instrument Sans); centred hero with badge, headline, two buttons; bento grids without reason; identical cards with same radius, border, shadow; nested cards; decorative pills, status dots that show no real status, sparkle icons, mixed icon sets, emoji as icons; glassmorphism and repeated animations; generic 3D art; placeholder avatars; copy that could sit on a competitor's site; fabricated stats, invented dashboard data, fake testimonials; light-gray text, poor dark-mode contrast; hard keyboard operation. Author states cards, gradients, badges are valid when purposeful. [opened] — [supercharge.design](https://supercharge.design/blog/60-signs-of-ai-slop-in-ui-design)
- Search summary of other designers: indigo/Inter default traced to Tailwind defaults and training-data averages; "slop is design with no author"; changing the font is the highest-leverage fix. Several are tool-vendor posts; no measurement. [snippet] — [Kosta Canatselis](https://world.hey.com/kostac/spot-the-slop-a-ui-designer-s-guide-to-fixing-ai-defaults-4c448c9c), [BuiltIn](https://builtin.com/articles/ai-design-slop-era), [DEV](https://dev.to/alanwest/why-every-ai-built-website-looks-the-same-blame-tailwinds-indigo-500-3h2p)
- Disputed point: a design critic's claim that slop differs from classic bad design (misalignment, clashing colours); AI UI is often polished but generic. [snippet, same search]

### Inferences
- For SwiftUI/macOS mockups the transferable tests are: fake data presented as real, decoration with no function, non-native controls where system controls exist, identical treatment of everything, no hierarchy tied to the task, missing real states (empty, error, permission denied, loading), placeholder content. Web-hero and gradient tells are mostly irrelevant to a menu-bar or settings app. Apple HIG/macOS best-practice sources were not researched in this note.

### Gaps
- No empirical UI-slop study; no macOS-specific tells found; HIG not covered.

## 3c. Observable signs: code and pull requests

### Takeaway
Experts judge code slop by reviewer burden and unproven correctness: large untested diffs the author cannot explain, extra scope, copy-paste, error-masking. Aggregate studies are vendor-run and conflicting.

### Cited Findings
- Willison (Dec 2025): a developer's job is to deliver code proven to work: seen working manually (paste commands and output, or a screen recording) plus an automated test that fails if the change is reverted; handing an untested large PR to a reviewer is rude; accountability stays with the human. [opened] — [Willison](https://simonwillison.net/2025/Dec/18/code-proven-to-work/)
- GitClear: more within-commit copy/paste, duplicate blocks, churn, "error-masking constructs" (+47%, 2026 report) and less refactoring. [snippet; vendor] — links above
- CodeRabbit: more readability, error-handling, excessive I/O findings in AI-co-authored PRs. [snippet; vendor] — links above
- LLVM: "extractive" contributions, those costing more review than they give, are the named harm. [opened] — [LLVM](https://llvm.org/docs/AIToolPolicy.html)

### Inferences
- Checkable diff criteria for a bug fix: root cause stated and reproduced; a test that fails before and passes after; minimal diff scoped to the bug; no unrelated refactors or new abstractions; no swallowed errors or broad try/catch added; no duplicated logic; author can explain every line.

### Gaps
- No primary-source list of "code slop tells" beyond maintainer policies and vendor reports.

## 4. What maintainers and companies ask for

### Takeaway
Policies converge on: disclose AI use, a human who fully understands and is accountable, review before submitting, small changes, human-written PR text; they differ on strictness (Gentoo bans, Ghostty/LLVM allow with conditions).

### Cited Findings
- Ghostty: disclose tool and extent; human must fully understand and be able to explain changes without AI; human review and edit of issue/discussion text; no AI-generated art/audio/video; slop may get contributors on a public block list; maintainers exempt; Ghostty itself is built with substantial AI help. [opened] — [Ghostty](https://github.com/ghostty-org/ghostty/blob/main/AI_POLICY.md)
- LLVM: contributor is the author and accountable; review all output before asking others to; disclose in PR description/commit (e.g. `Assisted-by` trailer); PR descriptions human-written; no unattended agents or auto-posting review bots; no AI for `good first issue`; "extractive" label and escalation; new contributors should start small. [opened] — [LLVM](https://llvm.org/docs/AIToolPolicy.html)
- Gentoo (April 2024): bans contributions made with NLP AI tools, citing copyright, quality (plausible but meaningless output) and ethics; revisitable. [opened] — [Gentoo](https://wiki.gentoo.org/wiki/Project:Council/AI_policy)
- curl/Stenberg: considered dropping bounty money, fees (rejected as hostile), reputation penalties (weak); wants platform tooling; no checklist of signs. [opened] — [Stenberg](https://daniel.haxx.se/blog/2025/07/14/death-by-a-thousand-slops/)

### Inferences
- Common denominators map to rubric: disclosure present; author comprehension demonstrable; tests/proof included; diff small and focused; description written in the author's own words.

### Gaps
- Did not review other projects' policies (e.g. QEMU, NetBSD, Linux kernel, company policies); disclosure effectiveness is untested.

## 5. What distinguishes AI-assisted work that is not slop

### Takeaway
The difference is verification, ownership and specificity, not tool use. Ghostty and LLVM both permit AI use; Willison does not treat all AI content as slop.

### Cited Findings
- Willison: not all AI-generated content is slop; slop is the unreviewed, unwanted subset. [opened] — [Willison 2024](https://simonwillison.net/2024/May/8/slop/)
- Ghostty is itself written with substantial AI help but requires understanding and disclosure. [opened] — [Ghostty](https://github.com/ghostty-org/ghostty/blob/main/AI_POLICY.md)
- LLVM allows AI docs that a contributor reviews and edits, and opt-in review tools with a human in the loop. [opened] — [LLVM](https://llvm.org/docs/AIToolPolicy.html)
- DORA: AI amplifies existing practice; outcomes depend on the organisation's system. [opened, headline] — [DORA](https://dora.dev/research/2025/dora-report/)
- METR: even the productivity picture is mixed and developers misjudge their own speed (self-assessment is unreliable evidence of quality). [snippet] — [METR](https://metr.org/blog/2025-07-10-early-2025-ai-experienced-os-dev-study/)
- Wikipedia: warns that fixing surface signs is not the same as fixing underlying issues. [opened] — [Wikipedia](https://en.wikipedia.org/wiki/Wikipedia:Signs_of_AI_writing)

### Inferences
- Non-slop markers: the human can defend choices; evidence of verification (run output, screenshots, test that fails first); specificity to this app and codebase; scope matched to the request; sources or repo references for factual claims; disclosure.

### Gaps
- No empirical study contrasting good AI-assisted work with slop on matched tasks.

## Weak or disputed signals (do not use in a rubric)
- Em dashes, "delve"-type vocabulary, rule-of-three, emoji bullets: dated, model-specific, common in human writing (Wikipedia page says so; em dash listed as historical).
- AI detector scores: error-prone, fooled by paraphrase [opened via Wikipedia]; LLM-as-judge slop labelling had kappa near 0 vs humans [opened, Shaib].
- Human gut feeling of "sounds like AI": near chance for most people in the cited study.
- Purple gradient/Inter: observational and web-specific; the source itself says these are valid when purposeful.
- Aggregate "AI code is worse" numbers: vendor-run, authorship inferred, conflicting with DORA.
- Workslop dollar figures: self-reported and extrapolated.
