import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mymausbot/remote/remote_controls.dart';

void main() {
  test('a pinched spot stays under the fingers and taps map back', () {
    final zoom = RemoteZoom()
      ..layout(const Size(400, 600), const Size(1600, 900));
    expect(zoom.scale, .25);
    // A wide desktop is centred in a tall viewport.
    expect(zoom.rect.top, closeTo(187.5, .01));
    expect(zoom.toScreen(const Offset(200, 300)), const Offset(800, 450));

    zoom.pinchStart(const Offset(100, 300));
    final under = zoom.toScreen(const Offset(100, 300))!;
    zoom.pinch(2, const Offset(100, 300));
    expect(zoom.zoom, 2);
    expect(zoom.toScreen(const Offset(100, 300))!.dx, closeTo(under.dx, .01));
    expect(zoom.zoomed, isTrue);

    zoom.pinch(10, const Offset(100, 300));
    expect(zoom.zoom, RemoteZoom.maxZoom);
    zoom.reset();
    expect(zoom.zoom, 1);
    expect(zoom.toScreen(const Offset(200, 300)), const Offset(800, 450));
  });

  test('the keyboard covers the screen without shrinking it', () {
    final zoom = RemoteZoom(center: false)
      ..layout(const Size(400, 640), const Size(1280, 2048));
    final scale = zoom.scale;
    zoom.layout(const Size(400, 300), const Size(1280, 2048), freeze: true);
    expect(zoom.scale, scale);
    // The tapped field near the bottom is brought above the keyboard.
    zoom.show(const Offset(640, 1900));
    final local = zoom.toLocal(const Offset(640, 1900));
    expect(local.dy, inInclusiveRange(0, 300));
    zoom.layout(const Size(400, 640), const Size(1280, 2048));
    expect(zoom.scale, scale);
  });

  test('panning past the edge hands the rest to page scrolling', () {
    final zoom = RemoteZoom(center: false)
      ..layout(const Size(400, 640), const Size(1280, 2048));
    // At zoom 1 the picture fills the viewport, so a drag only scrolls.
    expect(zoom.panBy(const Offset(0, -50)), const Offset(0, 50));
    zoom.zoom = 2;
    zoom.layout(const Size(400, 640), const Size(1280, 2048));
    expect(zoom.panBy(const Offset(0, -50)), Offset.zero);
    expect(zoom.view, const Offset(0, 50));
    expect(zoom.panBy(const Offset(0, 80)), const Offset(0, -30));
    expect(zoom.view, Offset.zero);
  });

  test('a double tap zooms in on its spot, and again fits the width', () {
    final zoom = RemoteZoom(center: false)
      ..layout(const Size(400, 640), const Size(1280, 2400));
    expect(zoom.scale, closeTo(400 / 1280, 1e-9));
    const spot = Offset(120, 300);
    final under = zoom.toScreen(spot)!;
    zoom.toggleAt(spot);
    expect(zoom.zoomed, isTrue);
    // A desktop page on a phone zooms until it reads at about its own size.
    expect(zoom.scale, closeTo(.8, 1e-9));
    expect(zoom.toScreen(spot)!.dx, closeTo(under.dx, .01));
    expect(zoom.toScreen(spot)!.dy, closeTo(under.dy, .01));
    zoom.toggleAt(spot);
    expect(zoom.zoom, 1);
    expect(zoom.toScreen(spot), under);

    // On a wide screen it still zooms in at least twice.
    final wide = RemoteZoom(center: false)
      ..layout(const Size(1100, 700), const Size(1280, 2400));
    wide.toggleAt(const Offset(1080, 20));
    expect(wide.zoom, 2);
    // Near an edge the view stays on the page.
    expect(wide.view.dx, lessThanOrEqualTo(wide.drawn.width - 1100 + .01));
  });
}
