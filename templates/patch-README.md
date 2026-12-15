# Try {{TITLE}} in Chromium

This folder holds a Chromium patch that implements [{{TITLE}}](../) natively, behind a runtime flag. Build Chromium
with it to try the proposal without its polyfill and to run its conformance tests against a real implementation.
Project Incubator updates the patch every day so that it still applies to the latest Chromium.

| | |
| --- | --- |
| Patch | [`{{PATCH_FILE}}`]({{PATCH_FILE}}) |
| Chromium revision | [`{{CHROMIUM_REVISION}}`](https://chromium.googlesource.com/chromium/src/+/{{CHROMIUM_REVISION}}) |
| Last verified | {{VERIFIED_DATE}}: it applied, built, and passed {{TESTS_PASSED}} of {{TESTS_TOTAL}} tests |
| Runtime flag | `{{FLAG}}` |

## What the patch implements

{{SUMMARY}}

### Not implemented yet

{{GAPS}}

## Before you start

You need a Chromium checkout that builds. Follow Chromium's
[Get the code](https://www.chromium.org/developers/how-tos/get-the-code/) guide for your platform. A first build
takes hours and needs about 100 GB of disk. These GN args keep the build smaller and faster:

```
is_debug = false
dcheck_always_on = true
is_component_build = true
symbol_level = 1
blink_symbol_level = 0
v8_symbol_level = 0
```

## Apply the patch

In your Chromium `src` folder, start a branch at the revision the patch was made against. Then apply two patches with
`git am`, which keeps each patch's commit message and author. The [base patch]({{BASE_PATCH_URL}}) goes first: it adds the
**Enable {{FAMILY}}** switch to `chrome://flags`, which every {{FAMILY}} patch shares, so you can stack several
proposals on one build. Apply it once, then this proposal's patch:

```sh
git fetch origin {{CHROMIUM_REVISION}}
git checkout -b {{BRANCH}} {{CHROMIUM_REVISION}}
gclient sync
git am path/to/{{BASE_PATCH_FILE}}
git am path/to/{{PATCH_FILE}}
```

The patch may also apply to a newer Chromium. If `git am` stops on a conflict, run `git am --abort` and use the
revision above, or try `git am -3` to let git merge it.

The patch changes these files:

{{FILES_CHANGED}}

## Build

```sh
autoninja -C out/Default chrome
```

To run the tests with Chromium's own runner, also build `blink_tests`.

## Turn on the feature

The feature is off until you turn it on. In your build of Chrome, open `chrome://flags`, search for
**Enable {{FAMILY}}**, set it to Enabled, and restart. That one switch turns on every {{FAMILY}} proposal whose patch
you applied.

To turn on only this proposal, or in `content_shell`, which has no flags page, use its Blink feature from the command
line:

```sh
out/Default/chrome --enable-blink-features={{FLAG}}
```

On Windows the browser is `out\Default\chrome.exe`, and on macOS it is
`out/Default/Chromium.app/Contents/MacOS/Chromium`.

## Try it

- [Demo](../polyfill/demo.html): open it in your build with the flag on. Without the polyfill, what you see comes from
  the patch.
- [Spec](../spec/): what the feature should do.
- [Polyfill](../polyfill/): compare your build against it in another browser.

## Run the tests

Run the proposal's [tests](../tests/) against your build:

```sh
CHROME=/path/to/chromium/src/out/Default/chrome node tools/run-tests.mjs {{PROPOSAL}}
```

To run them with Chromium's own runner, copy them into `third_party/blink/web_tests/wpt_internal/{{PROPOSAL}}/` and run:

```sh
vpython3 third_party/blink/tools/run_web_tests.py -t Default --additional-driver-flag=--enable-blink-features={{FLAG}} wpt_internal/{{PROPOSAL}}
```

## Changes since the last patch

{{CHANGES}}

## Feedback

Report problems with the patch, such as a crash or a difference from the spec, in this repository's
[issues]({{REPO_URL}}/issues) with "{{PROPOSAL}} patch" in the title. Say which patch and revision you used. Feedback on
the design goes in the proposal's issues too, without "patch" in the title.
