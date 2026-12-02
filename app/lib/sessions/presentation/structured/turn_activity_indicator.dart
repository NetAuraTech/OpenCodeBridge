// The structured view's the active turn's activity indicator (issue #161): a track of small squares
// with one larger square ping-ponging across while the turn runs.
//
// Extracted VERBATIM from the old `ui/structured_view.dart` (issue #468, the
// client track's P12b decomposition into the sessions domain's
// presentation): the old file's _TurnActivityIndicator - only the class names lost
// their leading underscore (the host and the extracted siblings reference them
// across files); nothing else changed.

import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

/// The Active turn's activity indicator (issue #161): a track of small
/// squares with one larger square that pings and pongs left to right and
/// back while the Turn runs (until the turn finishes or fails — then the
/// widget is simply not built, the label freezing to the turn's stats).
///
/// The motion is a per-frame ping-pong on its own [Ticker] (the same
/// self-driven clock opencode's shimmer uses, independent of the footer's
/// 200 ms duration tick), so it animates at the display's frame rate. The
/// large square eases out of the left edge, glides across at full speed,
/// eases to a full stop at the right edge — and all four turns happen
/// off-screen, so the bounce reads as a ball rolling between the two ends,
/// never stopping or teleporting on the track. As it passes, it brightens
/// the small squares it lights (a soft band of light, like opencode's
/// shimmer), and its rounded shape makes it read as a pulse of light rather
/// than a hard block. Its footprint is constant, so the text never reflows.
class TurnActivityIndicator extends StatefulWidget {
  const TurnActivityIndicator({super.key});

  @override
  State<TurnActivityIndicator> createState() => TurnActivityIndicatorState();
}

class TurnActivityIndicatorState extends State<TurnActivityIndicator>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker;

  /// The elapsed time the ticker last reported (it passes it to the callback
  /// each frame; `Ticker` itself keeps no running clock).
  Duration _elapsed = Duration.zero;

  /// One full left → right → left ping-pong, in milliseconds.
  static const int _periodMs = 2800;

  static const double _width = 46;

  static const double _height = 10;

  static const double _small = 4;

  static const double _large = 7;

  /// The small squares of the track, evenly spaced across [_width].
  static const List<double> _smallXs = <double>[1, 11, 21, 31, 41];

  /// opencode's `smootherstep` (tab-pulse.ts): a C2-smooth 0→1 S-curve.
  static double _smootherstep(double value) {
    final t = value.clamp(0.0, 1.0);
    return t * t * t * (t * (t * 6 - 15) + 10);
  }

  @override
  void initState() {
    super.initState();
    _ticker = createTicker((elapsed) {
      _elapsed = elapsed;
      setState(() {});
    });
    _ticker.start();
  }

  @override
  void dispose() {
    _ticker.dispose();
    super.dispose();
  }

  /// The cycle phase, 0 → 1 over the whole ping-pong (left → right → left),
  /// from the ticker clock.
  double get _phase {
    final phase = (_elapsed.inMilliseconds % _periodMs) / _periodMs;
    return phase.clamp(0.0, 1.0);
  }

  /// A smooth ping-pong: 0 at the left edge, 1 at the right edge, 0 again —
  /// a triangle wave (0→1 over the first half, 1→0 over the second) run
  /// through `smootherstep`, so the comet eases to a full, zero-velocity stop
  /// at each end (off-screen) and glides fastest through the middle. That is
  /// the organic "ball bouncing between the ends" motion, with no teleport.
  double get _bounce {
    final triangle = 1 - (1 - 2 * _phase).abs();
    return _smootherstep(triangle);
  }

  /// The comet's center: off the left edge at rest, off the right edge at the
  /// far turn, and back — so the bounce never lands in view.
  double get _cometCenter => -8 + _bounce * (_width + 16);

  /// The comet's left edge.
  double get _cometX => _cometCenter - _large / 2;

  /// The trail's brightness at a point on the track: a soft, symmetric band
  /// centred on the comet (opencode's shimmer light, direction-independent
  /// so it reads the same going right as coming back). 1 at the comet's
  /// centre, 0 once [_trailFalloff] away.
  double _trailAt(double index) {
    final distance = (index - _cometCenter).abs();
    return _smootherstep(1 - distance / _trailFalloff);
  }

  static const double _trailFalloff = 13;

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    final smallY = (_height - _small) / 2;
    final largeY = (_height - _large) / 2;
    return SizedBox(
      key: const ValueKey('turn-activity-indicator'),
      width: _width,
      height: _height,
      child: Stack(
        clipBehavior: Clip.hardEdge,
        children: [
          for (final x in _smallXs)
            Positioned(
              left: x,
              top: smallY,
              child: Container(
                width: _small,
                height: _small,
                // The dim track brightens as the comet passes over it (a
                // soft, symmetric band of light), then dims again.
                color: color.withValues(
                  alpha: 0.3 + 0.7 * _trailAt(x + _small / 2),
                ),
              ),
            ),
          // The bright comet, ping-ponging across the track on the Ticker;
          // clipped to the box so it enters from the left edge and exits the
          // right edge. Rounded, so it reads as a pulse of light (opencode's
          // shimmer) rather than a hard block sliding across.
          Positioned(
            left: _cometX,
            top: largeY,
            child: Container(
              key: const ValueKey('turn-activity-square'),
              width: _large,
              height: _large,
              decoration: BoxDecoration(
                color: color,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
