# writewake identity

![writewake lockups on white and charcoal backgrounds](preview.png)

**Every write leaves a wake.**  
SSD health and disk-write intelligence for Mac.  
[writewake.com](https://writewake.com)

The suffix names the intended background. All six assets have transparent backgrounds. The illustration above is a preview only.

| Use | Light background | Dark background | View box |
|---|---|---|---|
| Small icon, avatar | [Symbol](symbol-light.svg) | [Symbol](symbol-dark.svg) | 180 × 180 |
| Navigation, narrow headers | [Wordmark](wordmark-light.svg) | [Wordmark](wordmark-dark.svg) | 340 × 64 |
| README, cover, introduction | [Lockup](lockup-light.svg) | [Lockup](lockup-dark.svg) | 340 × 250 |

Use the symbol alone at small sizes. Prefer at least 20 px of width for the symbol, 100 px for the wordmark and 160 px for the stacked lockup. Leave clear space around the edges. Keep the aspect ratio and the three wake intensities intact.

The lowercase letters are custom vector outlines. The wake uses rounded strokes with two translucent secondary layers. There are no external fonts, raster images, scripts or external dependencies in the SVGs. Write **writewake** in lowercase everywhere, including at the start of a sentence. Use `writewake` in code style for the executable.

For adaptive GitHub presentation from the repository root:

```html
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="brand/lockup-dark.svg">
  <img src="brand/lockup-light.svg" width="240" alt="writewake">
</picture>
```
