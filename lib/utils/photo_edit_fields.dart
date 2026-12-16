import 'dart:convert';
import 'package:material_ui/material_ui.dart' show StringCharacters;
import '../models/album_model.dart';
import 'photo_metadata_override_helper.dart';

List<String> normalizePhotoTags(Iterable<String> values) {
  final unique = <String>{};
  for (final value in values) {
    final tag = value.trim();
    if (tag.isNotEmpty && tag.characters.length <= 16 && tag.length <= 128 && !RegExp(r'[\x00-\x1f]').hasMatch(tag)) unique.add(tag);
    if (unique.length == 12) break;
  }
  return List.unmodifiable(unique);
}

int? captureOffsetMinutes(Object? value) =>
    value is int && value >= -720 && value <= 840 ? value : null;
Map<String,Object?> dateFields(CaptureDate date) => {
  'dateLabel':date.dateLabel,'timeLabel':date.timeLabel,
  'takenAtMs':date.takenAtMs,'takenTimeSource':date.takenTimeSource,
};
Map<String,Object?> cityFields(CaptureCity city) => {
  'location':city.location,'resolvedCity':city.resolvedCity,'resolvedProvince':city.resolvedProvince,
};
CaptureDate? readCaptureDate(Object? raw) {
  if (raw is! Map || raw['dateLabel'] is! String || raw['timeLabel'] is! String ||
      raw['takenAtMs'] is! int? || raw['takenTimeSource'] is! String?) {return null;}
  final ms=raw['takenAtMs'] as int?;
  if(ms!=null && (ms < -8640000000000000 || ms > 8640000000000000)) return null;
  return (dateLabel:raw['dateLabel'] as String,timeLabel:raw['timeLabel'] as String,
    takenAtMs:ms,takenTimeSource:raw['takenTimeSource'] as String?);
}
CaptureCity? readCaptureCity(Object? raw) {
  if(raw is! Map || raw['location'] is! String || raw['resolvedCity'] is! String? || raw['resolvedProvince'] is! String?) return null;
  return (location:raw['location'] as String,resolvedCity:raw['resolvedCity'] as String?,resolvedProvince:raw['resolvedProvince'] as String?);
}

PhotoMetadataOverride captureSnapshot(PhotoItem p) => PhotoMetadataOverride.fromPhoto(p,originalDate:p.originalDate,originalCity:p.originalCity);

PhotoItem applyCapture(PhotoItem p,PhotoMetadataOverride data) => p.copyWith(
  replaceDate:true, replaceCity:true, originalDate:data.originalDate,originalCity:data.originalCity,
  capturedUtcOffsetMinutes:data.capturedUtcOffsetMinutes,
  dateLabel:data.date.dateLabel,timeLabel:data.date.timeLabel,takenAtMs:data.date.takenAtMs,takenTimeSource:data.date.takenTimeSource,
  location:data.city.location,resolvedCity:data.city.resolvedCity,resolvedProvince:data.city.resolvedProvince,
);

// A date and its nullable provenance share one HLC. A different clock owns the city.
Map<String,String> photoEditDelta(PhotoItem? before, PhotoItem after) {
  final a = before == null ? null : captureSnapshot(before);
  final b = captureSnapshot(after);
  final priorTags = before?.customTags.toSet() ?? const <String>{};
  return {
    if (a == null
        ? b.originalDate != null || after.capturedUtcOffsetMinutes != null
        : a.date != b.date || a.originalDate != b.originalDate ||
          a.capturedUtcOffsetMinutes != b.capturedUtcOffsetMinutes) 'captureDate':jsonEncode({
      ...dateFields(b.date),'dateOverridden':b.originalDate!=null,
      if(b.originalDate!=null)'originalDate':dateFields(b.originalDate!),
      'capturedUtcOffsetMinutes':b.capturedUtcOffsetMinutes,
    }),
    if (a == null
        ? b.originalCity != null || after.resolvedCity != null || after.resolvedProvince != null
        : a.city != b.city || a.originalCity != b.originalCity) 'captureCity':jsonEncode({
      ...cityFields(b.city),'cityOverridden':b.originalCity!=null,
      if(b.originalCity!=null)'originalCity':cityFields(b.originalCity!),
    }),
    for(final tag in priorTags.difference(after.customTags.toSet())) 'customTag:$tag':'0',
    for(final tag in after.customTags.toSet().difference(priorTags)) 'customTag:$tag':'1',
  };
}

Map<String,dynamic>? decodeCapture(String field,String value) {
  if(value.isEmpty || value.length>8192) return null;
  try {
    final raw=jsonDecode(value);
    if(raw is! Map<String,dynamic>)return null;
    if(field=='captureDate' && readCaptureDate(raw)!=null && raw['dateOverridden'] is bool &&
       raw['dateOverridden']==(readCaptureDate(raw['originalDate'])!=null)) {return raw;}
    if(field=='captureCity' && readCaptureCity(raw)!=null && raw['cityOverridden'] is bool &&
       raw['cityOverridden']==(readCaptureCity(raw['originalCity'])!=null)) {return raw;}
  } on FormatException {return null;}
  return null;
}

bool validEditField(String key,String value){
  if(key.startsWith('customTag:')){
    final tag=key.substring(10);
    return (value=='1'||value=='0') && normalizePhotoTags([tag]).contains(tag);
  }
  return (key=='captureDate'||key=='captureCity') && decodeCapture(key,value)!=null;
}

PhotoItem applyEditFields(PhotoItem p, Map<String,String> fields){
  final date=decodeCapture('captureDate',fields['captureDate']??'');
  final city=decodeCapture('captureCity',fields['captureCity']??'');
  final d=readCaptureDate(date), c=readCaptureCity(city);
  final tags=fields.keys.where((k)=>k.startsWith('customTag:')).toList()..sort();
  return p.copyWith(
    replaceDate:d!=null, originalDate:readCaptureDate(date?['originalDate']),
    capturedUtcOffsetMinutes:captureOffsetMinutes(date?['capturedUtcOffsetMinutes']),
    dateLabel:d?.dateLabel,timeLabel:d?.timeLabel,takenAtMs:d?.takenAtMs,takenTimeSource:d?.takenTimeSource,
    replaceCity:c!=null,originalCity:readCaptureCity(city?['originalCity']),
    location:c?.location,resolvedCity:c?.resolvedCity,resolvedProvince:c?.resolvedProvince,
    customTags:tags.isEmpty?null:[for(final k in tags) if(fields[k]=='1') k.substring(10)],
  );
}

Map<String,String> parseEditFields(Object? raw) {
  if(raw is! Map)return const {};
  return Map.unmodifiable(<String,String>{
    for(final e in raw.entries)
      if(e.key is String && e.value is String && validEditField(e.key as String,e.value as String))
        e.key as String:e.value as String,
  });
}
