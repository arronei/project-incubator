# Mistakes that broke a Chromium build

Every patch writer and reviewer checks a new patch against this list before it's built. Add each new compile
break here, with the fix, the day it happens.

| Mistake | Fix | First seen |
| --- | --- | --- |
| A struct member that's a native reference, such as `const AtomicString& keyword;` (the `chromium-rawref` clang plugin rejects it) | Store the value (`const AtomicString keyword;`) or use `raw_ref<T>` | builtin-commands, 2026-12-17 |
| A new event handler IDL attribute (`attribute EventHandler onfoo;`) with no C++ accessor | Add `DEFINE_ATTRIBUTE_EVENT_LISTENER(foo, kFoo)` in `core/dom/events/event_target.h` (or the class that owns it), plus `foo` in `event_type_names.json5` | confirm-attribute, 2026-12-17 |
| `String::Substring()`, which doesn't exist in WTF | `String::substr(pos, len)` (WTF `String` has no `Left()` or `Right()` either: use `substr(0, n)`) | formatter-attribute, 2026-12-17 |
| A CSS property with custom storage (no `field_template`) and no `stored_on_extra_field` | List its fields from `computed_style_extra_fields.json5` in `stored_on_extra_field` | outline-radius, 2026-12-17 |
| A new CSS property missing from the exhaustive switch in `css_property_equality.cc` | Add a `case CSSPropertyID::kFoo:` comparing its fields | outline-radius, 2026-12-17 |
| A keyword in both `keywords` and `runtime_enabled_keywords` of a property | Put a runtime-gated keyword only in `runtime_enabled_keywords` | visibility-visually-hidden, 2026-12-16 |
| An attribute reflected as an element reference that isn't in `IsElementReflectionAttribute` (a DCHECK at runtime) | Add it in `core/dom/element.cc` | matchvalue-attribute, 2026-12-16 |
| A shared class's DCHECK that limits its values (for example `ToggleEvent` allowing only `open`/`closed`) when the patch passes new ones | Grep the constructor you call for DCHECKs and widen them behind the feature | reveal-attribute, 2026-12-17 |
| A C array indexed with a variable in Blink (`-Wunsafe-buffer-usage` is on for third_party/blink, and warnings are errors) | Use `std::array` / `std::to_array` and `.at()`/`[]` on it | date-media-queries, 2026-12-17 |
| A `primitive` extra field whose type isn't in make_computed_style_base.py's `ALIGNMENT_ORDER` (for example `CSSValueID`) with no `field_size` | Give it a `field_size` (as `TouchAction` and `PseudoId` do) | image-rendering, 2026-12-17 |
| Old WTF names such as `EqualIgnoringASCIICase` (renamed to `EqualIgnoringAsciiCase`; likewise other `ASCII` → `Ascii` helpers) | Grep the base for the exact name before using it | image-placeholder-attribute, 2026-12-17 |
| `strcmp`, `strlen` and other libc string calls in Blink (also unsafe-buffer errors) | Compare with `std::string_view(a) == b` | date- and system-media-queries, 2026-12-17 |
| ICU i18n headers that pull in `unicode/displayoptions.h` (it trips `-Wshadow`, an error in Blink) | Wrap the ICU includes in `#pragma clang diagnostic push` / `ignored "-Wshadow"` / `pop` | format-attribute, 2026-12-17 |
| `LayoutObject::StyleRef()` (LayoutObject only has `Style()`, which returns a reference) | `layout_object->Style()` | selection, 2026-12-17 |
| `@supports blink-feature(Feature)` in html.css for a feature that only `implied_by` turns on (it reads the flag directly and ignores `implied_by`, so chrome://flags users get no UA styles) | `@supports blink-feature(Feature) or blink-feature(HTMLAdditions)` | chart-element review, 2026-12-17 |
| `g_empty_string.GetString()` (`g_empty_string` is already a `String`; `GetString()` is on `AtomicString`) | Use `g_empty_string` or `String()` | rating-input, 2026-12-17 |
| `String::StartsWith` (renamed) | Use `starts_with` | json-templates, 2026-12-17 |
| `ReflectOnly=("a","b")` keywords missing from `core/html/keywords.json5` | Add each value to the html keywords list (bindings use `keywords::kA`) | tabs-element, 2026-12-17 |
| Assuming the `style_adjuster.cc` ElementType switch has a `default` | It is exhaustive: add `case ElementType::kHTMLYourElement:` to the list of plain types | include-element, 2026-12-17 |
| Overriding a virtual (e.g. `HTMLTemplateElement::InsertedInto`) that another patch may also add | Stacked patches collide; put a short call in an existing override where one exists | json-templates + tooltip-template, 2026-12-17 |
| Calling a core method from `modules/` that isn't exported (links in a static build, fails in the component build) | Add `CORE_EXPORT` to the method (or class) in core | note-element, 2026-12-17 |
| A media feature query (e.g. `@media (forced-colors: active)`) in a UA stylesheet (crashes every renderer at startup: UA sheets have no media values) | Use the media type `@media ua-forced-colors` | rating-input, 2026-12-17 |
| A rule in `html.css` whose rightmost compound has no type, id, class or attribute (e.g. `tab > :not(label)`, `:open`, `*`): it goes in the universal bucket and fails `VerifyUniversalRuleCount` in every renderer | Key the rule on a tag, or put it in a sheet that is added only when the element appears (`EnsureDefaultStyleSheetsForElement`) | tabs-element, 2026-12-17 |
| A `HeapVector<Struct>` of a `DISALLOW_NEW` struct holding `Member`s, without vector traits (static_assert `kCanClearUnusedSlotsWithMemset`) | Add `WTF_ALLOW_CLEAR_UNUSED_SLOTS_WITH_MEM_FUNCTIONS(blink::Struct)` at global scope after the struct | scroll-sync, 2026-12-17 |
| A file-local type named like a Blink class (e.g. `enum class Filter` in an anonymous namespace): ambiguous with `blink::Filter` | Give local types specific names | image-rendering, 2026-12-17 |

Generic checks that catch most of these:
- Every identifier you call exists with that exact signature at the base commit: open the header.
- Every `switch` over an enum or `CSSPropertyID` you extended: grep for a neighbouring value and add your case.
- Every generated name (`CSSPropertyID::k…`, `CSSValueID::k…`, `html_names::k…Attr`, `keywords::k…`,
  `event_type_names::k…`) has its json5 entry in the patch.


Stacking (found by the 2026-12-23 dry run of every patch, not by a compile):
- A `case` you add to a switch must carry its own body, or go BEFORE an existing label of the group (at its start or
  in its middle), never as a bare `case kX:` right before the group's statement or at the end of your insertion. The same
  goes for a case placed just above an existing `return`: another patch can insert into that same gap. Never as a bare
  `case kX:` at the end of your insertion. apply-patches.py keeps both patches' insertions in order; another patch's
  `case kY: return ...;` can land right after your bare case, which then silently returns kY's value.
- Never edit a shared line (an enum's `kLast...` alias, a `a_ || b_ ||` chain, an existing `case` list): insert your
  own new line in a gap no other patch uses. Two patches editing the same line is a conflict the script can't solve.

## From the 2026-12-24 full build on new Chromium main
- Forward-declare a type with the tag upstream uses (`struct FrameLoadRequest;`, not `class`): a mismatch is `-Wmismatched-tags`, an error on Windows.
- Never forward-declare a type that is a `using` alias (`PhysicalOffset` is `PhysicalFixedOffset<LayoutUnit>`): include its header.
- Inside a member function, a member function named like a type (`FormControlType()`) hides the type: spell the type in full (`mojom::blink::FormControlType`).
- Two stacked patches must not both add the same override (`ParseAttribute` on `HTMLDataElement`): if another published patch already overrides a virtual on a shared class, use a different hook.
- New LayoutObject methods start with `NOT_DESTROYED();`.
- A new external ComputedStyle type must be added to `ALIGNMENT_ORDER` in make_computed_style_base.py.
- Give every new ComputedStyle field a `field_group` (usually `"*"`): the root group is nearly full when every patch is stacked.
- A heap hash collection created with `MakeGarbageCollected` or held in a `Persistent` must be `GCedHeapHashSet`/`GCedHeapHashMap`: `HeapHashSet`/`HeapHashMap` are DISALLOW_NEW.
- `To<HTMLFormControlElementWithState>(form_control)` is ambiguous: cast the argument to `Element&` first.
- `KURL::HasOpaquePath()` is private: use `IsHierarchical()`.
- Walking a WTF `Vector` with raw iterators trips `-Wunsafe-buffer-usage`: use `base::span`. Narrow `size_t` with `base::checked_cast`.
- Sorted name maps (css_selector.cc pseudo maps) have few gaps: when another patch already inserts in the same gap, match the name in code outside the map instead.
- Include the header for every type you call into (`CSSParserContext`, `LayoutText`, `Document`, `TextAffinity`): a forward declaration from elsewhere isn't enough.
- Calling a ContainerNode collection getter (`CommandInvokers()`, `PopoverInvokers()`) needs `core/dom/node_lists_node_data.h` in that .cc, or the link fails with an undefined `EnsureCachedCollection`.
- `base::kPiDouble`/`kPiFloat` are gone: use `std::numbers::pi`/`pi_v<float>`. `BoxPainterBase` is abstract: paint fill layers through `BoxFragmentPainter`.
- A file-local constant with the same name as one in `blink::` (`kThumbPart` vs core/scroll/scroll_types.h) is ambiguous once the file is inside `namespace blink`: give it a specific name (`kSliderThumbPart`).
- A new element class must override `GetElementType()` (as `HTMLFieldSetElement` does): the generated `IsA`/`DynamicTo`/`To` compare the element type, not the tag name, so without it every downcast fails silently.
- `CSSProperty::Flags` live in a 44-bit field (`flags_`; 42 bits upstream, widened by the patches that need it, in a byte-identical hunk). A flag above the field's width is silently dropped from every property. Take the next free bit (43 is `kValidForTooltip`) and widen the field in the same shared hunk if needed.

- **Blink APIs that changed at the 2026-12-25 sync.** `DEFINE_STATIC_LOCAL` and `std_lib_extras.h` are gone: use `static base::NoDestructor<T>` (`base/no_destructor.h`), including `base::NoDestructor<Persistent<T>>` for GC'd singletons. `NodeEventContext::GetNode()` now returns `Node&`, not `Node*`. toolbar-element and link-delegation were dropped from the full build for these.

- **New members on HTMLInputElement.** Its constructor static_asserts that `input_type_` sits 8 bytes after `size_`: `size_` plus one full 32-bit word of bit-fields. Adding any member or bit-field between `size_` and `input_type_` breaks the build; put new members at the end of the class.

- **A switch case that falls through to its neighbor.** Another patch can insert its own case between them, with no merge conflict and no compile error, and the first case then runs the other patch's code. Seen when line-numbers' `::marked-line()` in `css_selector.cc` fell through to `::highlight()` and highlight-attribute's `::token()` landed between them, so reading `selectorText` crashed. Give every case a patch adds its own body (or `break`/`return`), and never rely on falling through into a case the patch didn't write. (line-numbers + highlight-attribute, 2026-12-25)

- **A heap collection of a forward-declared type in a header.** A header with a HeapVector, HeapHashSet or HeapHashMap of Member<T> where T is only forward-declared fails with "sizeof of an incomplete type", often in a generated v8_*.cc. Include T's header. (selector-observer, 2026-12-25)

- **`IsDescendantOf()` while nodes are being inserted.** `Node::IsDescendantOf()` returns false when the two nodes' `isConnected()` differs. During `InsertedInto()`, later nodes of the same inserted subtree still have the old value, so it says false for them. Walk `parentNode()` instead. (toggle-button, 2026-12-25)

- **A `switch` with no `default` over a Chromium enum that another patch extends.** Each patch compiles alone, but the stack fails with `-Wswitch` and `-Wreturn-type`. A `case` for the other patch's value isn't a fix, because the patch must also build without it. Don't switch over the enum again: call the Chromium function that already handles it, which the other patch extends. (connectors switched over `StylePositionAnchor::Type`, pointer-anchor adds `kPointer`, 2026-12-29)

- **New keywords on a CSS property that has no `field_group`.** The property's field sits directly in `ComputedStyleBase`, and more keywords can make it wider. That class holds 160 bits, and plain Chromium uses 158, so a few patches together overflow it and `ASSERT_SIZE(ComputedStyle, ...)` in `computed_style.cc` fails. Give the property `field_group: "*"`; don't raise the size. (chart-element widened `caption-side` from 1 to 3 bits, 2026-12-29)

- **A new entry in `core/frame/settings.json5`.** The generated `web_settings_impl_set_from_strings.cc` calls a setter of the same name on `WebSettingsImpl` for every entry. Add that setter to `public/web/web_settings.h` and `core/exported/web_settings_impl.{h,cc}`. A quick compile of the changed files doesn't show the error; only the full build does. (system-media-queries, 2026-12-31)

- **An inline `Trace()` in a header that only forward-declares a member's type.** `visitor->Trace(member_)` needs the whole type. Declare `Trace()` in the header and define it in the `.cc` file. (system-media-queries, 2026-12-31)
