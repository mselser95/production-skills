import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../tokens/tokens.dart';

/// The busy indicator of a [Button]: an open ring, turning once per [DsDuration.slower]. It is drawn in the colour it is given, is
/// decorative (the parent says "busy" to assistive technology), and does not move when the platform asks to reduce motion.
class Spinner extends StatefulWidget {
  const Spinner({required this.color, super.key});

  /// The side of the square the ring fits in.
  static const double size = DsSpace.inlineMd;

  final Color color;

  @override
  State<Spinner> createState() => _SpinnerState();
}

class _SpinnerState extends State<Spinner> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: DsDuration.slower,
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reduce = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    if (reduce) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      unawaited(_controller.repeat().orCancel.catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          builder: (BuildContext context, Widget? child) => CustomPaint(
            size: const Size.square(Spinner.size),
            painter: _RingPainter(widget.color, _controller.value),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.color, this.turn);

  final Color color;
  final double turn;

  @override
  void paint(Canvas canvas, Size size) {
    const stroke = DsBorderWidth.medium;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = stroke;
    final rect = (Offset.zero & size).deflate(stroke / 2);
    const sweep = math.pi * 1.5;
    canvas.drawArc(rect, turn * 2 * math.pi, sweep, false, paint);
  }

  @override
  bool shouldRepaint(_RingPainter oldDelegate) =>
      oldDelegate.turn != turn || oldDelegate.color != color;
}
