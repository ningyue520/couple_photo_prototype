enum HomeTab { albums, timeline, moments }

enum TimelineZoomLevel {
  day('日'),
  month('月'),
  year('年');

  const TimelineZoomLevel(this.label);
  final String label;

  TimelineZoomLevel get nextCycle => switch (this) {
    TimelineZoomLevel.day => TimelineZoomLevel.month,
    TimelineZoomLevel.month => TimelineZoomLevel.year,
    TimelineZoomLevel.year => TimelineZoomLevel.day,
  };
}

enum TimelineFilter {
  all('全部'),
  coupleTogether('双人合照'),
  motion('动态照片'),
  still('静态照片'),
  hearts('心动精选'),
  whispers('有悄悄话');

  const TimelineFilter(this.label);
  final String label;
}
