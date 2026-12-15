part of 'album_library_store.dart';

extension LibraryPhotoEdits on AlbumLibraryStore {
  AlbumSortMode get albumSortMode => _sortMode;
  List<String> get customAlbumOrderIds => _orderIds;

  void setAlbumPinned(String albumId,bool pinned){
    if(_storageFrozen||_disposed)return;
    final i=_albums.indexWhere((a)=>a.albumId==albumId);
    if(i<0||_albums[i].isPinned==pinned)return;
    _albums[i]=_albums[i].copyWith(isPinned:pinned);
    _commitLocalOrder();
  }
  void setAlbumSortMode(AlbumSortMode mode){
    if(_storageFrozen||_disposed||mode==_sortMode)return;
    _sortMode=mode;
    _commitLocalOrder();
  }
  void commitAlbumReorder(List<String> ids){
    if(_storageFrozen||_disposed)return;
    final next=AlbumOrderHelper.normalizeCustomOrderIds(_albums,ids);
    if(_sortMode==AlbumSortMode.custom&&listEquals(next,_orderIds))return;
    _sortMode=AlbumSortMode.custom;
    _orderIds=List.unmodifiable(next);
    _commitLocalOrder();
  }
  void _commitLocalOrder(){
    _notifyLibraryDataChanged();
    _scheduleWrite();
  }

  bool isSearchablePhoto(PhotoItem p)=>!_hiddenSearchIds.contains(p.id)&&OfflineVisionService.isPublicAnalyzablePath(p.assetPath);
  Set<String> get hiddenSearchIds=>Set.unmodifiable(_hiddenSearchIds);
  void setHiddenSearchIds(Iterable<String> ids){
    final next=ids.toSet();
    final removed=next.difference(_hiddenSearchIds);
    if(removed.isEmpty&&next.length==_hiddenSearchIds.length)return;
    _hiddenSearchIds=next;
    _revokeSearch(removed);
    _notifyLibraryDataChanged();
  }
  void _revokeSearch(Iterable<String> ids){
    if(ids.isNotEmpty)unawaited(OfflineVisionService.instance.removePhotosFromIndex(ids));
  }

  List<String> allActiveCustomTags()=> <String>{
    for(final a in _albums)for(final p in a.photos)if(isSearchablePhoto(p))...p.customTags,
  }.toList(growable:false);

  Future<List<PhotoItem>> batchRestorePhotoDateAndCity(List<PhotoItem> photos)=>
      batchUpdatePhotoDateAndCity(photos,const PhotoDateCityEdit.restore());

  Future<List<PhotoItem>> batchUpdatePhotoDateAndCity(List<PhotoItem> photos,PhotoDateCityEdit edit) async =>
    _editPhotos(photos,(current){
      final edits=PhotoMetadataOverrideHelper.apply(current.map(captureSnapshot).toList(),edit);
      return [for(var i=0;i<current.length;i++)applyCapture(current[i],edits[i])];
    });

  List<PhotoItem> batchUpdatePhotoCustomTags(List<PhotoItem> photos,{required Iterable<String> add,Iterable<String> remove=const []}){
    final deleted=remove.toSet();
    final added=normalizePhotoTags(add);
    return _editPhotos(photos,(current)=>[for(final p in current)p.copyWith(customTags:[
      ...p.customTags.where((t)=>!deleted.contains(t)),...added,
    ])]);
  }

  // Resolve the whole selection again before touching any album. No await between
  // authorization, transformation and replacement, including multi-album edits.
  List<PhotoItem> _editPhotos(List<PhotoItem> selected,List<PhotoItem> Function(List<PhotoItem>) transform){
    if(_disposed||_storageFrozen)throw StateError('Library unavailable');
    final requested={for(final p in selected)p.id:p};
    final slots=<String,(int,int)>{};
    for(var ai=0;ai<_albums.length;ai++){
      final photos=_albums[ai].photos;
      for(var pi=0;pi<photos.length;pi++){
        final p=photos[pi],target=requested[p.id];
        if(target==null)continue;
        if(!isSearchablePhoto(p)||slots.containsKey(p.id)||target.assetPath!=p.assetPath)throw StateError('Selection changed');
        slots[p.id]=(ai,pi);
      }
    }
    if(slots.length!=requested.length)throw StateError('Missing selection');
    final current=[for(final id in requested.keys)_albums[slots[id]!.$1].photos[slots[id]!.$2]];
    final updated=transform(current);
    final copies=<int,List<PhotoItem>>{};
    final changes=<String,Map<String,String>>{};
    final owners=<String,String>{};
    for(var i=0;i<updated.length;i++){
      final p=updated[i];
      final delta=photoEditDelta(current[i],p);
      if(delta.isEmpty)continue;
      final (ai,pi)=slots[p.id]!;
      final album=_albums[ai];
      copies.putIfAbsent(ai,()=>List.of(album.photos))[pi]=p;
      changes[p.id]=delta;
      owners[p.id]=album.albumId;
    }
    if(copies.isEmpty)return current;
    for(final e in copies.entries){
      _albums[e.key]=_albums[e.key].copyWith(photos:List.unmodifiable(e.value));
    }
    _notifyLibraryDataChanged();
    _scheduleWrite();
    _emitLocalMutation(LocalLibraryMutationEvent(kind:LocalLibraryMutationKind.photoMetaUpdated,albumId:owners.values.first,
      photos:updated,photoIds:changes.keys.toList(),payload:{'edits':changes,'owners':owners}));
    return updated;
  }
}
