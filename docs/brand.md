# Minutes

Minutes writes up your meetings, privately, on your Mac.

The name is the product: Minutes, as in the minutes of a meeting. One word, capital M. Don't add "AI" or "App" to it.

## Mark

`Brand/banner.png` is the brand image. It is 1408 by 704 pixels, exactly twice as wide as it is tall. The app icon sits beside the name and the line "Private meeting notes, written on your Mac.", on warm paper with a faint sound wave along the bottom.

`Brand/social-preview.png` is the same lockup at 1280 by 640, with the four headline features underneath, for link previews (the repository's Settings › Social preview).

The mark is a sound wave: seven rounded bars, the tallest just left of center, like a voice caught mid-sentence.

- `Brand/app-icon.png` and `Brand/app-icon.svg` are the app icon: white bars on a rounded square that runs from coral at the top left to raspberry at the bottom right. `tools/make-icon.swift` draws the macOS icon set from the same shapes.
- `Brand/mark.svg` and `Brand/mark.png` are the bars alone, in the gradient, for light backgrounds.
- `Brand/wordmark.svg` is the name, set in Inter Bold and kept as outlines. Do not retype or redraw the letters.

Use the app icon at the sizes Apple already expects. Do not put words inside the rounded square, recolor the bars, or stretch the square into a rectangle.

## Min

![Min in five poses: waving hello, listening with headphones, thinking, writing, and celebrating](images/min.png)

Min is the app's character: the tallest bar of the mark, come to life, with a pencil tucked behind its ear. One soft coral-to-raspberry bar with a small face (two dark eyes with a glint, rosy cheeks, a little smile that opens when it talks). No arms, no extra parts: Min acts by stretching, leaning and bouncing. It stretches with your voice like a level meter, leans toward what it's talking about, and its pencil leaves its ear to write the notes. Poses: wave, listen (headphones), think (thought bubble), write, point, celebrate (eyes closed with joy).

Min shows people around the welcome guide and turns up in the main window's quiet moments: the home screen, "Listening…" before the first words, "Writing your notes…", transcribing a file, and the empty Ask tab. Not on busy screens, and never more than once per view.

Min is drawn in code (`Minutes/Views/Min.swift`); `--selftest-onboarding` draws every pose and each place it appears. Min speaks in short, friendly lines, still plain: "I write down what's said as it happens, right here on your Mac."

## Color

| Role | Hex | Use |
| --- | --- | --- |
| Coral | `#FA7345` | Start of the gradient, top left of the icon; the banner's sound wave, faintly |
| Raspberry | `#DB2E5C` | End of the gradient; the feature line on the social preview |
| Ink | `#221A22` | The wordmark and headlines |
| Soft ink | `#6B5C63` | The tagline and secondary text |
| Paper | `#FBF6F1` | The banner field and the background of product shots |

Inside the app, Minutes follows the system accent color. Speaker labels use the system teal, orange, purple, pink, indigo, green, brown and cyan, in that order.

## Type

Brand images use Inter (SIL Open Font License): Bold for the name, Medium for the tagline, SemiBold for short feature lines.

The app uses the system's own fonts:

- **New York** (the system serif, `Font.display`) for titles only: a meeting's title, the headings in its notes, a question asked about it, the home screen, the welcome guide's page titles and Min's captions.
- **SF** for everything else: body text, controls, lists, the sidebar.

Notes, transcripts and answers read in one column, at most 700 pt wide (about 75 characters), with 48 pt margins (`Reading`). Body text is 15 pt with about 1.45× line height. Sections get room above them (36 pt before a section heading); a heading stays close to what it heads; list items sit a little closer than paragraphs. When in doubt, add space rather than lines or boxes.

## Voice

Short and plain. Say what happened in the meeting and what Minutes did about it. In sentences people read, say "on your Mac" rather than "on-device". When you need one line: "Private meeting notes, written on your Mac."

## Making the images

```sh
swift tools/make-brand.swift Brand    # banner, social preview, icon, mark and wordmark (needs Inter installed)
"$BIN" --selftest-brand-shots docs/images   # product shots from the app's own views, with made-up data (Debug build)
```

`$BIN` is the Debug build's executable; see [CLAUDE.md](../CLAUDE.md#self-tests-headless-run-the-built-binary).
