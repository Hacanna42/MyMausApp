import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_language.dart';

/// The sky behind the star art; the native launch screens use the same colour
/// so the hand-off to Flutter does not flash.
const splashSky = Color(0xFF83B5FC);
const _splashInk = Color(0xFF152744);
const _dotInk = Color(0xFF233861);
const _dotPale = Color(0xFF5B8ED7);

/// Concept A, "톡, 하고 등장": the star drops in, bounces once and settles
/// while three dots show the computer is still answering.
class StarSplash extends StatefulWidget {
  const StarSplash({super.key});

  @override
  State<StarSplash> createState() => _StarSplashState();
}

class _StarSplashState extends State<StarSplash>
    with SingleTickerProviderStateMixin {
  // Runs once; the splash is gone long before it ends.
  late final _clock = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 30),
  )..forward();

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final still = MediaQuery.disableAnimationsOf(context);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.dark.copyWith(
        statusBarColor: Colors.transparent,
        systemNavigationBarColor: splashSky,
      ),
      child: Semantics(
        label: tr('MyMausApp을 여는 중', 'Opening MyMausApp'),
        // Material gives the wordmark a text style while the splash sits
        // above the app's first screen.
        child: Material(
          color: splashSky,
          child: LayoutBuilder(
            builder: (context, constraints) {
              final size = math.min(constraints.maxWidth * .86, 320.0);
              return AnimatedBuilder(
                animation: _clock,
                builder: (context, _) {
                  final t = _clock.value * 30;
                  return Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Transform.translate(
                        offset: Offset(0, still ? 0 : _bounce(t) * size / 13),
                        child: Image.asset(
                          'assets/branding/splash-star.webp',
                          width: size,
                          height: size,
                          gaplessPlayback: true,
                          excludeFromSemantics: true,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text(
                        'MyMausApp',
                        style: TextStyle(
                          color: _splashInk,
                          fontFamily: 'IBM Plex Sans',
                          fontSize: 34,
                          fontWeight: FontWeight.w700,
                          height: 1.1,
                        ),
                      ),
                      const SizedBox(height: 26),
                      _Dots(step: still ? 0 : (t / .17).floor() % 3),
                    ],
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  /// One drop that loses energy within 0.65 s, then rests.
  static double _bounce(double t) {
    final left = 1 - (t / .65).clamp(0.0, 1.0);
    return left * left * math.cos(2 * math.pi * t / .5);
  }
}

class _Dots extends StatelessWidget {
  const _Dots({required this.step});
  final int step;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (var i = 0; i < 3; i++)
        Container(
          width: 6,
          height: 6,
          margin: EdgeInsets.fromLTRB(3.5, 0, 3.5, i == step ? 4 : 0),
          decoration: BoxDecoration(
            color: i == step ? _dotInk : _dotPale,
            shape: BoxShape.circle,
          ),
        ),
    ],
  );
}
