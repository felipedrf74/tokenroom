# Provider icons

Tokenroom shows each provider's own icon (`ProviderMark`, from `Shared/UI/ProviderIcons.xcassets`). The icons belong to their owners, and Tokenroom isn't affiliated with them. Use them as they come: never redraw, recolour, stretch or crop one. Official marks that come without a square of their own (`iconIsMark`) sit whole on a white tile with clear space. Add an icon only from its owner's brand page or official GitHub, and record it here.

| Provider | Asset | Source | Terms |
| --- | --- | --- | --- |
| X Subscription | `XSubscriptionLogo` (SVG) | [X brand toolkit](https://about.x.com/en/who-we-are/brand-toolkit), `logo.svg` | X Trademark Guidelines |
| Grok Build, Grok Bot, Claude, Cursor, OpenAI | `ProviderBuild`, `ProviderBot`, `ProviderClaude`, `ProviderCursor`, `ProviderGPT` | The Mac app's icons since 1.x | — |
| OpenAI API | `ProviderGPT` | Shares OpenAI's icon. OpenAI's own kit (openai.com/brand) asks you to accept its usage terms first. | openai.com/brand, usage terms |
| Antigravity | `ProviderAntigravity` (PNG, 540 px) | antigravity.google/press | Google's logo and trademark rules |
| Devin | `ProviderDevin` (SVG, own square) | devin.ai/brand (Cognition's "Brand Logos 2026") | none published |
| Z.ai | `ProviderZai` (SVG, own square) | github.com/zai-org/GLM-5, `resources/logo.svg` | none published |
| Kimi Code | `ProviderKimi` (SVG, mark) | moonshotai.github.io/Branding-Guide, "K only" | All rights reserved |
| MiniMax | `ProviderMiniMax` (SVG, mark) | github.com/MiniMax-AI/MiniMax-01, `figures/minimax.svg` (the 2026 brand book sits behind a terms checkbox) | minimax.io/brand-vi: use as specified |
| OpenCode Go | `ProviderOpenCode` (SVG, mark) | opencode.ai/brand, square logo for light backgrounds (redundant `clipPath`/`mask` wrapper removed so CoreSVG doesn't clip the left edge) | none published |
| OpenRouter | `ProviderOpenRouter` (SVG, mark) | openrouter.ai/brand, glyph in grape | Don't stretch, recolour or remix |
| DeepSeek | `ProviderDeepSeek` (SVG, mark) | github.com/deepseek-ai/awesome-deepseek-integration, `docs/_logo svg/ICON.svg` | Don't modify; only where you integrate DeepSeek (Tokenroom does); don't imply partnership |
| Moonshot | `ProviderMoonshot` (PNG from the 460 px JPEG, own square) | The MoonshotAI GitHub organization's avatar (moonshot.ai offers only a white wordmark) | none published |
| Vercel AI Gateway | `ProviderVercel` (SVG, mark) | vercel.com/geist/brands, `vercel-icon-light.svg` | Don't modify; don't imply endorsement |
| Anthropic API | `ProviderAnthropic` (SVG, mark) | anthropic.com/press-kit, Anthropic symbol in Slate | anthropic.com/legal/trademark-guidelines: no changes to colour or proportion; keep clear space |
| GitHub Copilot | `ProviderCopilot` (SVG, mark, black) | brand.github.com, GitHub Logos kit, the Copilot icon, as downloaded | Don't modify or recolour; don't imply affiliation. GitHub's terms ask for written permission to use it; added on September 26, 2026 at the owner's direction, without it. |

## Menu-bar glyphs

The macOS menu bar draws each provider as a monochrome template silhouette (`ProviderGlyph`, `Tokenroom/Assets.xcassets/Glyph*.imageset` or a clean transparent-mark SVG from `Shared/UI/ProviderIcons.xcassets`). `ProviderMark` assets are kept untouched; Claude, Cursor and Antigravity use SwiftUI shapes at menu size. Dedicated `Glyph*` assets are derived mechanically from the official asset's alpha channel or vector paths (removing only transparent margins or solid backgrounds, never redrawing). Rendering menu-bar glyphs as monochrome templates follows macOS status-bar conventions (matching `GlyphBuild`, `GlyphGPT`, and `ProviderCopilot`) at the maintainer's direction; setting a provider's `assetName` to `nil` reverts that provider's own mark and menu-bar glyph to its monogram.

- **Reused official SVGs:** `ProviderCopilot`, `ProviderKimi`, `ProviderMiniMax`, `ProviderOpenRouter`, `ProviderDeepSeek`, `ProviderVercel`, `ProviderAnthropic`.
- **Dedicated macOS template glyphs:** `GlyphBuild`, `GlyphBot`, `GlyphGPT`, `GlyphDevin` (official path without black square), `GlyphZai` (official `.st23` Z paths), `GlyphOpenCode` (official two-tone paths via `fill-opacity`).
- **Custom shape / monograms:** Claude (`ClaudeMark`), Cursor (`CursorMark`), Antigravity (`AntigravityMark`). The Cursor and Antigravity template assets remain as references. OpenAI API (`OA`, to stay distinct from `GlyphGPT` beside it), Moonshot (`MS`, JPEG source), xAI API (`XA`, waiting on official kit).

## Waiting

- **xAI API:** xAI's kit (linked from x.ai/legal/brand-guidelines) refuses scripted downloads. Download it in a browser, then add `ProviderXAI`.

## App Store

Third-party logos can draw questions in App Review (guideline 5.2). If a reviewer asks, the monograms are still in the app: returning `nil` from `Provider.assetName` for a provider brings its monogram back everywhere.
