import 'package:material_ui/material_ui.dart';
import '../models/album_model.dart';
import '../services/album_library_store.dart';
import '../theme/app_theme.dart';
import '../widgets/glass_toast.dart';
import '../widgets/photo_custom_tag_sheet.dart';
import '../widgets/photo_date_city_edit_sheet.dart';

Future<void> editPhotoSelection(BuildContext context,AdaptivePhotoTheme theme,
    AlbumLibraryStore store,List<PhotoItem> photos,{required bool tags}) async {
  if(photos.isEmpty || store.isStorageFrozen)return;
  if(!tags){
    await showPhotoDateCityEditSheet(context,theme:theme,photos:photos,onApply:store.batchUpdatePhotoDateAndCity);
    return;
  }
  final common=photos.first.customTags.toSet();
  for(final photo in photos.skip(1)){
    common.retainAll(photo.customTags);
  }
  final edited=await showPhotoCustomTagSheet(context:context,theme:theme,initialTags:common,suggestions:store.allActiveCustomTags());
  if(edited==null||!context.mounted)return;
  try{
    store.batchUpdatePhotoCustomTags(photos,add:edited.toSet().difference(common),remove:common.difference(edited.toSet()));
  }on StateError{
    GlassToast.show(context,'照片或图库状态已变化，请重新选择',theme:theme);
  }
}
