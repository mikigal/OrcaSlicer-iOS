# Renderer

`SceneRenderer` draws the plate, models and the sliced preview with Metal.

## Toolpaths

The shader reads the engine's `sc_preview_move` buffer directly, without a copy. A line is a strip of two triangles that always faces the camera and is shaded as if it were round. The only extra memory is an index of 4 bytes for each drawn line. Layers are ranges of that index, so the layer slider changes two numbers.

Colours come from the line type or from a value of the move: speed, width or height. `ToolpathStyle` also hides line types. The reduced picture is off then, because one can see inside.

## Measured on an iPhone 15 Pro

iOS 27.3, 2027-01-02, `ios/scripts/app/benchmark-device.sh`, with colourings and hidden line types. A synthetic vase, 10,000 moves per layer, turning on the screen, which ran at 60 frames a second at most.

| Moves | Picture | GPU, whole print | GPU, close up | Frames a second | App memory |
|---|---|---|---|---|---|
| 1 million | complete | 7.9 ms | 6.8 ms | 60 | 257 MB |
| 5 million | complete | 42.2 ms | 25.7 ms | 27 to 44 | 395 MB |
| 5 million | reduced | 6.2 ms | 6.8 ms | 60 | 393 MB |
| 10 million | complete | 76.0 ms | 57.3 ms | 14 to 19 | 568 MB |
| 10 million | reduced | 8.3 ms | 7.2 ms | 60 | 566 MB |

The reduced picture leaves out inner walls and infill below the top layers. Real prints have a larger share of outside lines than this vase, where it is 1 in 16. iOS still allowed the app 2.8 GB with 10 million moves loaded; the engine's own memory during slicing is not part of this.

Two other ways to build a line were slower and are gone: a prism with 8 vertices like upstream's libvgcode (117 ms for 10 million moves), and the same strip without instancing (112 ms).

## What follows for the preview

- Memory is not the limit, as long as the core keeps only the compact moves.
- Up to about 1 million moves can always be drawn completely.
- Above 1.5 million lines, `isReduced` draws the outside and the top visible layers with up to 500,000 lines. Use it while the view moves, and draw everything once it rests. One top layer is not enough: one sees deep into sparse infill.
- Lines thinner than about two pixels are shaded like the surface they belong to. Shaded as round lines they form a moiré pattern.
- libvgcode is not needed.
