import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

typedef Annotation = Map<String, dynamic>;

List<Annotation> annotations(SharedPreferences prefs, String id) {
  final synced = prefs.getString('study.notes.$id');
  if (synced != null) {
    return List<Annotation>.from(jsonDecode(synced)['items'] as List);
  }
  final rows = <Annotation>[];
  for (final raw
      in prefs.getStringList('video.annotations.$id') ?? const <String>[]) {
    try {
      final item = jsonDecode(raw);
      if (item is Annotation &&
          item['ms'] is int &&
          item['ms'] >= 0 &&
          item['name'] is String &&
          const [0, 1, 2].contains(item['tab']) &&
          (item['tab'] != 2 ||
              item['end'] is int && item['end'] > item['ms'])) {
        rows.add(item);
      }
    } on FormatException {
      // A broken legacy entry should not prevent playback.
    }
  }
  rows.sort((a, b) => (a['ms'] as int).compareTo(b['ms']));
  return rows;
}

// The list keeps every clip. Only non-overlapping intervals split the track.
class RecordTimeline {
  RecordTimeline(List<Annotation> sorted, this.duration) {
    var previousEnd = 0;
    for (final row in sorted) {
      final start = row['ms'] as int;
      if (start >= duration) continue;
      if (row['tab'] == 1) marks.add(start);
      if (row['tab'] != 2 || start < previousEnd || row['end'] > duration) {
        continue;
      }
      clips.add(row);
      previousEnd = row['end'];
    }
  }
  final int duration;
  final clips = <Annotation>[];
  final marks = <int>[];
  bool get isEmpty => clips.isEmpty && marks.isEmpty;
  String? titleAt(double position) {
    for (final clip in clips) {
      if (position < clip['ms']) break;
      if (position < clip['end']) return clip['name'];
    }
    return null;
  }
}

class ChapterTrack extends SliderTrackShape with BaseSliderTrackShape {
  const ChapterTrack(this.timeline);
  final RecordTimeline timeline;

  @override
  void paint(
    PaintingContext context,
    Offset offset, {
    required RenderBox parentBox,
    required SliderThemeData sliderTheme,
    required Animation<double> enableAnimation,
    required TextDirection textDirection,
    required Offset thumbCenter,
    Offset? secondaryOffset,
    bool isEnabled = false,
    bool isDiscrete = false,
  }) {
    final track = getPreferredRect(
      parentBox: parentBox,
      offset: offset,
      sliderTheme: sliderTheme,
    );
    if (track.isEmpty || timeline.duration <= 0) return;
    final canvas = context.canvas;
    final paint = Paint();
    final rtl = textDirection == TextDirection.rtl;
    canvas.save();
    canvas.translate(rtl ? track.right : track.left, track.center.dy);
    if (rtl) canvas.scale(-1, 1);
    final progress = rtl
        ? track.right - thumbCenter.dx
        : thumbCenter.dx - track.left;
    double x(int ms) => track.width * ms / timeline.duration;
    void segment(int from, int to, bool clip) {
      if (to <= from) return;
      final span = x(to) - x(from);
      final gap = (span * .2).clamp(0.0, 1.5);
      final left = x(from) + (from == 0 ? 0 : gap);
      final right = x(to) - (to == timeline.duration ? 0 : gap);
      final half = clip ? 3.0 : 2.0;
      final block = RRect.fromRectAndRadius(
        Rect.fromLTRB(left, -half, right, half),
        const Radius.circular(1.6),
      );
      canvas.drawRRect(
        block,
        paint..color = clip ? Colors.white60 : Colors.white30,
      );
      if (progress > left) {
        canvas.save();
        canvas.clipRect(Rect.fromLTRB(left, -half, progress, half));
        canvas.drawRRect(block, paint..color = Colors.white);
        canvas.restore();
      }
    }

    int last = 0;
    for (final clip in timeline.clips) {
      segment(last, clip['ms'], false);
      segment(clip['ms'], clip['end'], true);
      last = clip['end'];
    }
    segment(last, timeline.duration, false);
    for (final time in timeline.marks) {
      final point = x(time);
      canvas.drawRRect(
        RRect.fromLTRBR(
          point - 1.5,
          -5,
          point + 1.5,
          5,
          const Radius.circular(1.5),
        ),
        paint..color = const Color(0xffffbc45),
      );
    }
    canvas.restore();
  }
}
