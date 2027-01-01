# Toolpath renderer

Draws the sliced preview with Metal. The shader reads the engine's `sc_preview_move` buffer directly, without a copy. A line is a strip of two triangles that always faces the camera and is shaded as if it were round. The only extra memory is an index of 4 bytes for each drawn line. Layers are ranges of that index, so the layer slider changes two numbers.

## Measured on an iPhone 15 Pro

iOS 27.3, 2027-01-01, `ios/scripts/app/benchmark-device.sh`. A synthetic vase, 10,000 moves per layer, turning on the screen. The phone was already warm (thermal state "serious"). The display ran at 60 frames a second at most.

| Moves | Content | GPU, whole print | GPU, close up | Frames a second | App memory |
|---|---|---|---|---|---|
| 1 million | all lines | 7.9 ms | 6.8 ms | 60 | 251 MB |
| 5 million | all lines | 50.7 ms | 32.9 ms | 22 to 35 | 392 MB |
| 10 million | all lines | 83.6 ms | 60.5 ms | 12 to 18 | 564 MB |
| 10 million | outside only | 6.8 ms | 6.8 ms | 60 | 527 MB |

"Outside only" leaves out inner walls and infill, which is 1 line in 16 here. Real prints have a larger share. iOS still allowed the app 2.8 GB with 10 million moves loaded; the engine's own memory during slicing is not part of this.

Two other ways to build a line were slower and are gone: a prism with 8 vertices like upstream's libvgcode (117 ms for 10 million moves), and the same strip without instancing (112 ms).

## What follows for the preview

- Memory is not the limit, as long as the core keeps only the compact moves.
- Up to about 1 million moves can always be drawn completely.
- Above that, draw the outside and the top visible layer while the view moves, and everything once it rests.
- Lines thinner than a pixel cause a moiré pattern from afar. Still to be fixed.
- libvgcode is not needed.
