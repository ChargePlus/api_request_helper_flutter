# api_request_helper_flutter

Unpublished HTTP-layer library (`publish_to: none`) wrapping GET / POST /
PUT / DELETE over `package:http` with retries. Consumed by git URL from
all three apps and dozens of their local domain packages, which gitignore
`pubspec.lock`:

- **chargeplus_customer** pins it by full commit SHA in every
  `pubspec.yaml` that depends on it (23 today), and pins
  `exceptions_flutter` the same way. It moves only through a bump PR,
  which can pick any commit, a `develop` merge included, so a change can
  reach it before a release.
- **chargeplus_partner** and **chargeplus_customer_web** name no ref, so
  they track `main`: a release reaches them on their next `pub get`.

Depends on `exceptions_flutter` (git, no ref) for `ServiceException`.

## Process: pstack

pstack is the process here (`.claude/settings.json` enables the plugin at
project scope). Start non-trivial work with `/pstack:poteto-mode` and read
`.claude/extensions/pstack.md` first: it lists the hard stops and the
add-on gates. The review gates are in `.claude/extensions/review/gates.md`;
they stop at Ezra's review and never merge. Codex, where it is available,
is a pstack subagent (`.claude/agents/codex.md`). `AGENTS.md` points Codex
back at this file — keep repo guidance here.

This repository is public on GitHub: never commit keys, tokens, internal
hostnames or customer data.

## Blast-radius rules

- Breaking changes land in lockstep by default: the library PR merges
  only with matching PRs ready in all three apps (as common_widgets_flutter
  #52 did). For a change that touches very many call sites, Ezra may
  approve add new, migrate callers, delete old across releases instead.
  chargeplus_partner and chargeplus_customer_web track `main`, so a
  release that carries a Breaking change goes out together with their
  PRs' merges, never before.
- This library sits under EVERY network call the fleet makes: behavior
  changes (retries, headers, status-to-exception mapping) are de facto
  breaking even when signatures don't change.

## Logging and secrets (recent hardening — don't regress)

- Request/response logging is gated behind `kDebugMode` and redacts
  sensitive keys at every depth (maps, lists of maps). When touching
  logging, extend the sensitive-key list and add a test proving the value
  is redacted.

## Verify (CI mirrors `./script.sh` option 3)

- `dart format --line-length 80 --set-exit-if-changed lib test`
- `flutter analyze lib test`
- `very_good test -j 4 --coverage --test-randomize-ordering-seed random`
- CI = VeryGood `flutter_package` workflow with `min_coverage: 30`,
  plus semantic PR titles and a spell check over ALL markdown files —
  a typo in any `.md` fails the build.

## Releases and repo facts

- Git Flow release: version bump on `release/X.Y.Z`, merge to
  main + develop, bare-semver tag (last 1.9.1, next 1.10.0). Cut it with
  the `cut-release` skill.
- Pubspec floor is `flutter >=3.38.1` — mind it when adding deps.
