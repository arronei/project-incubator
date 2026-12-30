# Try {{TITLE}} in Chromium

This folder holds a Chromium patch that implements [{{TITLE}}](../) natively, behind a runtime flag. Build Chromium
with it to try the proposal without its polyfill and to run its conformance tests against a real implementation.
Web Platform Incubator (WPI) updates the patch every day so that it still applies to the latest Chromium.

| | |
| --- | --- |
| Patch | [`{{PATCH_FILE}}`]({{PATCH_FILE}}) · <a href="{{PATCH_FILE}}" download>Download</a> |
| View the changes | [Side-by-side diff]({{DIFF_URL}}), with the changed files listed on the left |{{DEMO_ROW}}
| Chromium revision | [`{{CHROMIUM_REVISION}}`](https://chromium.googlesource.com/chromium/src/+/{{CHROMIUM_REVISION}}) |
| Status | {{STATUS}} |
| Runtime flag | `{{FLAG}}` |

## Checks

WPI publishes a patch as soon as it's written, marked as not built or tested yet, and fills in these
results as they come in, on the revision above. Its
[quality gates](https://github.com/arronei/web-platform-incubator#quality-gates) say what each check covers and what none of
them cover yet.

{{CHECKS}}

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

In your Chromium `src` folder, start a branch at the revision the patch was made against, then apply it with `git am`,
which keeps the patch's commit message and author:

```sh
git fetch origin {{CHROMIUM_REVISION}}
git checkout -b {{BRANCH}} {{CHROMIUM_REVISION}}
gclient sync
python3 path/to/apply-patches.py path/to/{{PATCH_FILE}}
```

[`apply-patches.py`](https://github.com/arronei/web-platform-incubator/blob/main/tools/apply-patches.py) runs `git am` for you. The patch stands alone, and you can stack it
with other {{FAMILY}} patches made on the same day: list them all in one command, or run it again for each. Every patch
carries the same **Enable {{FAMILY}}** switch for `chrome://flags`, and where two patches add entries to the same spot in
one of Chromium's lists, the script keeps both. It stops only on a conflict that needs a person.

The patch may also apply to a newer Chromium. If the script stops on a conflict, run `git am --abort` and use the
revision above.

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

{{TRY}}

## Run the tests

Run the {{TESTS}} against your build:

```sh
CHROME=/path/to/chromium/src/out/Default/chrome CHROME_ARGS=--enable-blink-features={{FLAG}} node tools/run-tests.mjs {{PROPOSAL}}
```

To run them with Chromium's own runner, copy them into `third_party/blink/web_tests/wpt_internal/{{PROPOSAL}}/` and run:

```sh
vpython3 third_party/blink/tools/run_web_tests.py -t Default --additional-driver-flag=--enable-blink-features={{FLAG}} wpt_internal/{{PROPOSAL}}
```

{{FIREFOX}}## Changes since the last patch

{{CHANGES}}

## Feedback

Report problems with the patch, such as a crash or a difference from the spec, in this repository's
[issues]({{REPO_URL}}/issues) with "{{PROPOSAL}} patch" in the title. Say which patch and revision you used. Feedback on
the design goes in the proposal's issues too, without "patch" in the title.

## License and credit

You can use, change and share the patch under the [BSD 3-Clause License]({{REPO_URL}}/blob/main/LICENSE), as long as you keep its
copyright notice. If keeping the notice isn't practical, a credit to Arron Eicholz with a link is enough.
To give credit, you can copy this line:

> Based on [{{TITLE}}]({{REPO_URL}}/tree/main/{{PROPOSAL}}) by Arron Eicholz

Chromium's own code in it stays under [Chromium's license](https://chromium.googlesource.com/chromium/src/+/main/LICENSE).
