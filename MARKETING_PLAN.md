# Storage & RAM Doctor — 0 → 1,000+ GitHub Stars Marketing Plan

> Built using principles audited via `audition` (`open-source-strategy` + `cold-start-strategy`). Core truth: **1,000 stars don't come from spam — they come from one unmistakable "aha" screenshot + a real before/after proof + coordinated launches on Tuesday–Wednesday US Pacific mornings.**

---

## 1. Positioning & Viral Hook

- **One-liner (GitHub About, 350 chars max):**
  > Cross-platform (macOS + Windows) Agent Skill that audits real disk bloat & hidden RAM pressure safely. Read-only native scans, zero deps, driver-leak detection, 10 languages + RTL, offline interactive HTML report, and Before → After receipts.
- **Why people star it instantly:**
  - *Pain:* Every dev & laptop owner hates "System Data is 120 GB" and "why is my 16 GB machine swapping?"
  - *Fear:* Everyone distrusts random `rm -rf` AI advice and sketchy paid cleaner apps (CleanMyMac / CCleaner).
  - *Proof:* Real verified receipt (**+13.3 GiB freed, 272,449 cache files pruned, Brave safely skipped, 5.0 GB swap diagnosed**) + a gorgeous offline dark/light/Arabic RTL report.
- **Primary Differentiator:** Existing `SKILL.md` cleanup skills are **disk-only & macOS-only**. This is **Windows + macOS + honest RAM diagnostics + Before → After proof** in one zero-dependency skill.

---

## 2. Target Funnel (How to Hit 1,000+ Stars)

| Channel | Realistic Star Contribution | Hook / Format |
| :--- | :---: | :--- |
| **Hacker News (`Show HN`)** | 150 – 500 | Story + technical honesty (zero-dep bash/PS 5.1, avoiding macOS CLT & MS Store python stubs, `PoolNonpagedBytes` driver leaks, anti-RAM-booster stance) |
| **Reddit (3–4 high-fit subs)** | 150 – 350 | Native demo GIF/video + real Before/After numbers (never link-dump!): `r/ClaudeCode`, `r/cursor`, `r/macapps`, `r/MacOS`, `r/Windows11`, `r/developers` |
| **X / Twitter & LinkedIn video thread** | 150 – 300 | 27s `demo.mp4` + thread comparing "Generic AI `rm -rf` vs Read-only Doctor" — tag AI coding communities organically |
| **YouTube Short / TikTok / Reels** | 100 – 250 | 30s vertical cut of freeing 13.3 GB in 30 seconds without deleting a single personal file (also huge in **Arabic tech community!**) |
| **Awesome Lists & Skill Directories** | 100 – 250 | Submit to `skills.sh`, `awesome-claude-skills`, `awesome-agent-skills`, `awesome-mac`, `awesome-windows`, **DevHunt** |
| **Product Hunt** | 50 – 150 | Launch after v1.5 Windows live-test badge is green |

*Bonus moat:* **Arabic tech audience (`العربية`).** Almost zero developer/AI tools ship native **Arabic RTL** out of the box. Sharing the Arabic RTL screenshot (`assets/screenshot-ar.png`) on X, LinkedIn, and Arabic dev YouTube/Discord groups unlocks a massive underserved sharing wave!

---

## 3. Exact 4-Week Execution Calendar

### Week 1 — Foundation & Trust Proof (Before Big Push)
- [ ] Verify green GitHub Actions CI badge on both `macos-latest` and `windows-latest` (`scan_win.ps1` AST check!).
- [ ] Recruit **3–5 Windows 10/11 testers** (friends / Discord / `r/Windows11` feedback thread) to run `scan_win.ps1` and confirm real-world WSL2 VHDX + OneDrive + `PoolNonpagedBytes` output. Fix any bug immediately.
- [ ] Publish v1.5.0 GitHub Release with `demo.mp4` attached.
- [ ] Seed first **20–40 stars** from personal network, dev Discords, and honest feedback requests.
- [ ] Submit PRs to 3–5 relevant **Awesome lists** & **skills.sh**.

### Week 2 — Flagship Launch (Tue or Wed, 8:00–10:00 AM US Pacific)
- [ ] **Show HN post:**
  - Title: `Show HN: Storage & RAM Doctor – Read-only Mac/Win Agent Skill (no Python, no RAM boosters)`
  - First comment: Explain the engineering catches (`python3` Xcode CLT stub, MS Store stub, APFS clones vs `df`, OneDrive cloud-placeholder deletion trap, `PoolNonpagedBytes`, skipping running Brave safely). Reply thoughtfully to *every* comment within 20 min!
- [ ] **X / Twitter launch post** with `assets/demo.mp4` attached directly (native video gets 3–5× more reach than GitHub links!). Put repo link in reply #1.
- [ ] **LinkedIn post** with `assets/before-after.svg` + `assets/screenshot-dark.png` + `assets/screenshot-ar.png` carousel (before/after numbers drive comments & saves).
- [ ] **Dev.to / Hashnode technical post:** *"Why I Built a Disk & RAM Cleanup Skill Without Python (and Why 'Free RAM' Apps Lie)"*.

### Week 3 — Niche Communities & Arabic Wave
- [ ] Post genuinely tailored demos (NOT copy-paste!) to:
  - `r/ClaudeCode` & `r/cursor` (focus on `SKILL.md`, safety blocklists, zero-dep cross-platform design)
  - `r/macOS` / `r/macapps` (focus on Simulator/Xcode/APFS purgeable + Time Machine snapshots + skipping open Brave)
  - `r/Windows11` / `r/sysadmin` (focus on WSL2 VHDX compaction, WinSxS/DISM, OneDrive safety, `PoolNonpagedBytes`)
- [ ] **Arabic Tech Launch:** Record a 30s Arabic voiceover over `demo.mp4` showing the Arabic RTL screenshot → share in Arabic dev X, LinkedIn, Telegram & Discord communities.

### Week 4 — Product Hunt + Creator Outreach + Momentum Loop
- [ ] Submit to **DevHunt** and **Product Hunt** (after collecting 5+ user screenshots/testimonials in GitHub Discussions).
- [ ] DM **10–15 micro-creators** (5K–80K subs) covering Claude Code, Cursor, macOS tips, or Windows optimization with a short, honest note + the 27s `demo.mp4` (no spam).
- [ ] Ship **v1.6** driven by community issues (e.g., Spanish/French item localization, Linux `scan_linux.sh` support — Linux users LOVE starring cross-platform tools!).

---

## 4. High-Converting Copy Templates

### Hacker News First Comment (Draft)
> I built this because every AI answer I got for "my Mac/PC is slow and out of space" either suggested blind `rm -rf`, told me to run `sudo purge` / RAM boosters, or missed real culprits like WSL2 `ext4.vhdx` bloat and Windows `PoolNonpagedBytes` driver leaks.
>
> Key design choices:
> - **Zero deps / zero OS popups:** macOS uses `bash` + `perl` + built-in `osascript -l JavaScript` (never calls `/usr/bin/python3`, which triggers the Xcode CLT popup on fresh Macs). Windows uses pure PowerShell 5.1 (no `Add-Type`, no MS Store `python` stub).
> - **Read-only by default:** Hard blocklists, skips junctions/symlinks & iCloud/OneDrive cloud placeholders, prefers official tool cleaners (`brew cleanup`, `pnpm store prune`, `DISM`, `simctl`).
> - **Honest RAM diagnostics:** Groups multi-process browsers/Electron apps via `phys_footprint` / `WorkingSetPrivate`, flags swap thrashing & kernel pool leaks, and explicitly explains why cached RAM should be left alone.
> - **Real proof:** First run freed +13.3 GiB (272,449 cache files) while cleanly skipping open Brave Browser, with an offline interactive HTML Before → After receipt.
>
> Currently live-tested on macOS; actively looking for Windows 10/11 testers!

### Demand-Signal Reply (X / Reddit — non-spammy!)
> Watch out for deleting OneDrive placeholders or running `sudo purge` — they can either delete cloud files or temporarily slow things down. I just open-sourced a read-only Agent Skill (`storage-ram-doctor`) that audits storage + swap/driver leaks safely before changing anything. Happy to hear feedback if you try it: `https://github.com/omar-aloush/storage-ram-doctor`

---

## 5. Rules That Protect Conversion Rate
1. **README must sell in 5 seconds:** Hero banner → 1-line install → looping `demo.gif` → Before/After graphic → screenshots. (Already built!)
2. **Never buy/fake stars** — HN & Reddit catch it immediately and blacklist the repo.
3. **Always lead with real failures & honesty** (e.g., clearly stating what's tested on macOS vs seeking Windows testers builds massive credibility!).
4. **Ship Linux (`scan_linux.sh`) + 2nd language pack as v1.6** — each major release gives you another legitimate Reddit/X update cycle!
