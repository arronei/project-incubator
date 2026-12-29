# Web Platform Incubator design guide

<img src="logo/logo.svg" alt="Web Platform Incubator logo" width="160" height="160">

Web Platform Incubator (WPI) turns early ideas for HTML, CSS and JavaScript into Chromium patches, then builds and tests them. Its look is calm and warm: a teal frame, one amber light, plain words and clear results.

## Logo

| File | Looks like | Use it for |
| --- | --- | --- |
| [logo.svg](logo/logo.svg) | <img src="logo/logo.svg" alt="The logo" width="64" height="64"> | Light pages, at 32 pixels or larger |
| [logo-dark.svg](logo/logo-dark.svg) | <img src="logo/logo-dark.svg" alt="The logo for dark pages" width="64" height="64"> | Dark pages, at 32 pixels or larger |
| [logo-on-teal.svg](logo/logo-on-teal.svg) | <img src="logo/logo-on-teal.svg" alt="The logo with a thin border" width="64" height="64"> | The teal header. The border keeps the window visible |
| [favicon.svg](logo/favicon.svg) | <img src="logo/favicon.svg" alt="The browser tab icon" width="32" height="32"> | Browser tabs, and anything smaller than 32 pixels |
| [favicon-32.png](logo/favicon-32.png) | <img src="logo/favicon-32.png" alt="The browser tab icon as a PNG" width="32" height="32"> | Browsers that can't use an SVG icon. It is `favicon.svg` at 32 pixels, so export it again when that changes |
| [wordmark-light.svg](logo/wordmark-light.svg) | <img src="logo/wordmark-light.svg" alt="The logo with the name" height="48"> | The logo with the name, on light backgrounds |
| [wordmark-dark.svg](logo/wordmark-dark.svg) | <img src="logo/wordmark-dark.svg" alt="The logo with the name, for dark backgrounds" height="48"> | The logo with the name, on dark backgrounds |
| [logo-512.png](logo/logo-512.png) | <img src="logo/logo-512.png" alt="The logo as a square PNG" width="64" height="64"> | Places that only take a square picture |

- Use `logo/logo.svg` on light pages, `logo/logo-dark.svg` on dark pages, and `logo/logo-on-teal.svg` on the teal `band`.
- Use `logo/favicon.svg` for browser tabs and anything smaller than 32px.
- Use `logo/wordmark-light.svg` or `logo/wordmark-dark.svg` where the logo stands alone, such as a slide or a social picture. In a page header, use the logo and set the name as real text in `title`.
- Leave a quarter of the logo's width empty on every side.
- Write the name as "Web Platform Incubator", with all three capitals. The short name is "WPI". Where a page or document uses it, write "Web Platform Incubator (WPI)" the first time and "WPI" after that. File paths can use the short name alone.
- Don't stretch, tilt or recolor the logo, and don't add shadows, gradients or outlines. The only border is the one in `logo/logo-on-teal.svg`.
- Don't combine it with the Chromium, Chrome or W3C logos.

## Color

| Name | Light | Dark | Used for |
| --- | --- | --- | --- |
| `band` | `#0f6e74` | `#0f6e74` | WPI teal. The header band and the logo frame on light pages. The same in both themes, as on the HTML, CSS and JavaScript sites. |
| `on-band` | `#ffffff` | `#ffffff` | Text, links, icons and button borders on band. |
| `frame` | `#0f6e74` | `#1e8c92` | The logo frame. Lighter on dark pages so the logo stands off page. |
| `amber` | `#f5a21b` | `#ffb93b` | The warm light in the logo, and small solid accents next to it. Never text, never a status. |
| `egg` | `#e9f7f4` | `#e9f7f4` | The egg and the title bar in the logo. Not a page background. |
| `page` | `#ffffff` | `#161615` | Page background. |
| `text` | `#141414` | `#f3f3ef` | Headings and body text on page, mark and tab. |
| `soft` | `#55554f` | `#b9b9b2` | Secondary sentences, dates and table headings on page, mark and tab. Also the border of inputs and selects. |
| `link` | `#0f6e74` | `#7ad9d2` | Links on page and mark, the focus ring on page, and the bar on a chosen tab. |
| `mark` | `#eef8f7` | `#12302f` | Background of a hovered row or the item the address names. |
| `tab` | `#f1f1ed` | `#262624` | Background of a tab that is not chosen. |
| `line` | `#c9c9c4` | `#50504a` | Decorative rules between rows and around boxes. Too faint to be the only edge of a control: use soft there. |
| `ok` | `#1a7f37` | `#3fb950` | Passed. Always with a check mark or a word. On page. |
| `bad` | `#cf222e` | `#f85149` | Failed. Always with a cross or a word. On page. |
| `warn` | `#9a6700` | `#d29922` | Running, waiting or out of date. Always with a dot or a word. On page. |
| `footer` | `#141414` | `#0b0b0a` | Footer background, with on-band text. |
| `html-blue` | `#1572b6` | `#1572b6` | HTML Additions. Its header band and logo tile, and nothing on this site except its own logo. |
| `css-purple` | `#663399` | `#663399` | CSS Additions. Its header band and logo tile, and nothing on this site except its own logo. |
| `js-yellow` | `#efcb2e` | `#efcb2e` | JavaScript Additions. Its logo tile and home page header, and nothing on this site except its own logo. |
| `additions-gold` | `#ffb81c` | `#ffb81c` | The plus in the HTML and CSS Additions logos, and nothing else. Do not use it in place of amber. |

- `band` is the color people should remember. Use it for the header and the logo, and as `link` on light pages.
- `amber` is the warm light. Keep it to the logo and one small solid accent near it. It is too light to read as text on `page`, and it is not a warning color.
- Set text in `text` and secondary text in `soft`, on `page`.
- `ok`, `bad` and `warn` are for results only, and always come with a mark or a word.
- `html-blue`, `css-purple`, `js-yellow` and `additions-gold` belong to the HTML Additions, CSS Additions and JavaScript Additions sites. Here they appear only inside those sites' logos.

## Type

| Name | Size | Line height | Weight | Used for |
| --- | --- | --- | --- | --- |
| `title` | 48px | 1.05 | 800 | The site name in the header, once per page. 30px under 480px wide. |
| `section` | 26px | 1.2 | 700 | Main sections of a page. |
| `item` | 18px | 1.3 | 700 | A proposal name or the heading of a box. |
| `intro` | 19px | 1.45 | 400 | The one or two sentences under the title. At most 640px wide. |
| `body` | 16px | 1.5 | 400 | Everything else. |
| `small` | 15px | 1.45 | 400 | Table cells, card text and dates. |
| `label` | 14px | 1.3 | 600 | Field labels, table headings and tabs. Sentence case. |
| `code` | 14px | 1.45 | 400 | Element and attribute names, file names and commits. |

- Everything is Schibsted Grotesk, the same typeface as the HTML and CSS sites. Code is the reader's own monospace font.
- Use `title` once per page, `section` for main sections, `item` for names, `body` for text, and `small` in tables.
- Use sentence case everywhere, labels included. Don't set words in all capitals.
- Keep lines of text under 640px.

## Layout

| Name | Size | Used for |
| --- | --- | --- |
| `space-4` | 4px | Between a mark and its word. |
| `space-8` | 8px | Between buttons in a group. |
| `space-12` | 12px | Table cell padding, and under a card picture. |
| `space-16` | 16px | Between a heading and its content. Input padding. |
| `space-20` | 20px | Page side margin on small screens, and between cards. |
| `space-32` | 32px | Between rows of cards. Header bottom padding. |
| `space-48` | 48px | Header top padding. |
| `radius-row` | 4px | A highlighted row or card. |
| `radius-box` | 6px | Buttons, inputs, tabs, boxes and pictures. |

- Align everything to the left. Content is at most 1200px wide, with `space-20` at the sides on small screens.
- Separate groups with space first, then a `line` rule. Avoid boxes around boxes, and don't use shadows.
- Buttons, inputs and pictures use `radius-box`. Highlighted rows use `radius-row`.
- Anything to click or tap is at least 44px high, except links inside text and tables.
- The focus ring is 3px of `link`, or `on-band` on the band. Never remove it.

## Light and dark

- Every page has both. Follow the reader's system setting until they press the theme button, then remember their choice. All three sites share that choice.
- The teal `band` stays the same in both. The page, text, links and results change.
- Dark pages use `page` at #161615, the same warm black as the HTML and CSS sites.

## Icons

- Use as few as possible. The theme button has a moon and a sun, 18px, in the color of the text around them.
- Results use the characters ✓, ✗ and ●, and – where a table has no result yet. Don't use emoji.

## Writing

- Say what happened, then what it means: "2 of 43 tests fail. The patch is still published."
- Be honest about experiments: "They come with no guarantee that they build, work correctly, or are secure."
- Write element and attribute names as code, such as `<switch>`, and never let them turn into a real control on the page.
- Give dates in words, such as December 24, 2026, and times in Pacific time.
- Name the computers Local, Remote and Cloud.

## Health page pieces

The health page, [`index.html`](../index.html), uses all of these.

### Key facts

The two to four facts someone checks first, in one ruled row at the top of the health page.

- Each fact is a label, a value, and one line that explains it.
- Name the computer (Local, Remote or Cloud) in that line when the fact is about one machine.

### Needs attention

Problems with the whole run, above everything else on the page.

- Leave it out when there are none, which is most of the time.
- A problem with one proposal goes in that proposal's row, never here. A list that repeats the table hides the few lines that matter.

### Results

A check result: a mark, a word and a color, always together.

- `ok` with ✓ when it passed, `bad` with ✗ when it failed, `warn` with ● while it runs or when it is out of date.
- Write "Not run yet" in `soft` when there is no result.
- In a table column that names the check, the mark can stand alone, with – for no result. Give screen readers the word, and explain the marks next to the table.
- Never show the color alone. Never use `amber` or `band` for a result.

### Status bar and buttons

How many patches are in each state, as a bar and as buttons that filter the table.

- Keep one order everywhere: failing, needs a retest, not tested yet, passing, no patch yet.
- "Needs a retest" means that the patch changed after its last test, so its results are for an older version. Never count those as failing or passing.
- The bar only repeats the buttons, so hide it from screen readers.

### Tabs

Switches the table between all proposals, HTML, CSS and JavaScript.

- The chosen tab has the page background and a 3px `link` bar on top.
- Tabs are buttons with the `tab` role. The arrow keys move between them.
- Don't color the tabs blue, purple or yellow.

### Patch table

Every proposal, one per row, grouped by the state of its patch.

- Each group has a heading, a count, and one sentence that says what the state means.
- The first column is the proposal's folder name, linked to its spec, with the patch links under it.
- One column for each check, with a mark. Test counts show as "33/33".
- Details opens the reasons under the row: what each check found, and every test that failed.
- Under 900px, each row becomes a block and every mark gets its check's name. Don't shrink the text.

## With the HTML, CSS and JavaScript sites

- The three headers share one layout: a 64px logo, the name in `title`, links on the right, then a short introduction. Only the band color and the logo differ.
- Teal is for Web Platform Incubator, blue for HTML Additions, purple for CSS Additions and yellow for JavaScript Additions. Don't mix them.
- On the HTML, CSS and JavaScript sites, Web Platform Incubator appears as a text link or as its logo at 32px or larger beside its name. It never replaces the site's own logo.
- The HTML, CSS and JavaScript logos have their own guides: [HTML Additions](https://github.com/arronei/HTML-Additions/blob/main/home/logo/README.md), [CSS Additions](https://github.com/arronei/CSS-Additions/blob/main/home/logo/README.md) and [JavaScript Additions](https://github.com/arronei/JavaScript-Additions/blob/main/home/logo/README.md). Follow those for anything about those three marks.
