import '../core/errors/app_error.dart';
import 'wiki_history.dart';
import 'wiki_store.dart';

typedef WikiConflict = ({
  WikiRelation? base,
  WikiRelation? ours,
  WikiRelation? theirs,
});

class WikiMergePlan {
  WikiMergePlan._(
    this.localHead,
    this.remoteHead,
    this.automatic,
    this.conflicts,
    this.usedSnapshot,
    this.groups,
  );
  final String localHead, remoteHead;
  final Map<String, WikiRelation?> automatic;
  final Map<String, WikiConflict> conflicts;
  final bool usedSnapshot;
  final List<Set<String>> groups;

  /// Writes only to a private copy of the reviewed local input.
  String finish(
    WikiHistory output,
    WikiHistory remote,
    Map<String, WikiRelation?> choices,
  ) {
    if (choices.length != conflicts.length ||
        !choices.keys.every(conflicts.containsKey)) {
      throw const AppError(AppErrorCode.mergeUnresolved);
    }
    for (final group in groups) {
      if (!group.every(
            (id) => sameRelation(choices[id], conflicts[id]!.ours),
          ) &&
          !group.every(
            (id) => sameRelation(choices[id], conflicts[id]!.theirs),
          )) {
        throw const AppError(AppErrorCode.mergeUnresolved);
      }
    }
    if (output.head != localHead || remote.head != remoteHead) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    if (choices.isEmpty &&
        automatic.isEmpty &&
        output.ancestors(localHead).containsKey(remoteHead)) {
      return localHead;
    }
    return output.write(
      localHead,
      {...automatic, ...choices},
      merged: remote,
      otherHead: remoteHead,
      fastForward:
          choices.isEmpty &&
          remote.ancestors(remoteHead).containsKey(localHead),
    );
  }
}

/// Pure three-way oracle, also used for a unique Git ancestor snapshot.
WikiMergePlan compareWikiSnapshots(
  Map<String, WikiRelation> base,
  Map<String, WikiRelation> ours,
  Map<String, WikiRelation> theirs,
  String localHead,
  String remoteHead, {
  bool usedSnapshot = true,
  Iterable<String>? changedIds,
  Iterable<Iterable<String>> transactions = const [],
}) {
  final updates = <String, WikiRelation?>{};
  final conflicts = <String, WikiConflict>{};
  for (final id
      in (changedIds ?? {...base.keys, ...ours.keys, ...theirs.keys}).toList()
        ..sort()) {
    final a = ours[id], b = theirs[id], original = base[id];
    if (sameRelation(a, b) || sameRelation(b, original)) continue;
    if (sameRelation(a, original)) {
      updates[id] = b;
    } else {
      conflicts[id] = (base: original, ours: a, theirs: b);
    }
  }
  final groups = <Set<String>>[];
  for (final tx in transactions) {
    final group = tx.where((id) => !sameRelation(ours[id], theirs[id])).toSet();
    if (group.length < 2) continue;
    for (final prior in groups.toList()) {
      if (prior.any(group.contains)) {
        group.addAll(prior);
        groups.remove(prior);
      }
    }
    groups.add(group);
  }
  groups.removeWhere((g) => !g.any(conflicts.containsKey));
  for (final group in groups) {
    for (final id in group) {
      conflicts[id] = (base: base[id], ours: ours[id], theirs: theirs[id]);
      updates.remove(id);
    }
  }
  return WikiMergePlan._(
    localHead,
    remoteHead,
    Map.unmodifiable(updates),
    Map.unmodifiable(conflicts),
    usedSnapshot,
    List.unmodifiable(groups.map((g) => Set<String>.unmodifiable(g))),
  );
}

/// Content-addressed revision DAG. Only a unique maximal common ancestor is
/// usable. A reliable Git base may bridge independently migrated old histories.
WikiMergePlan prepareWikiMerge(
  WikiHistory ours,
  WikiHistory theirs, {
  WikiStore? gitBase,
}) {
  if (ours.store.libraryId != theirs.store.libraryId ||
      gitBase != null && gitBase.libraryId != ours.store.libraryId) {
    throw const AppError(AppErrorCode.wikiLibraryMismatch);
  }
  final a = ours.head, b = theirs.head;
  final left = ours.ancestors(a), right = theirs.ancestors(b);
  final common = left.keys.toSet().intersection(right.keys.toSet());
  final best = {...common};
  for (final id in common) {
    final r = left[id]!;
    best.remove(r.first);
    best.remove(r.second);
  }
  if (best.length != 1) {
    if (gitBase == null) throw const AppError(AppErrorCode.wikiBaseUnavailable);
    return compareWikiSnapshots(
      gitBase.relations,
      ours.store.relations,
      theirs.store.relations,
      a,
      b,
    );
  }
  final baseId = best.single;
  final changed = <String>{};
  for (final graph in [left, right]) {
    for (final entry in graph.entries) {
      if (!common.contains(entry.key)) changed.addAll(entry.value.changes.keys);
    }
  }
  // A merge delta is relative to its first parent. Follow that chain when
  // reconstructing the base, even when another edge led us to this ancestor.
  final baseline = <String, WikiRelation>{};
  final unresolved = {...changed};
  String? cursor = baseId;
  while (cursor != null && unresolved.isNotEmpty) {
    final revision = left[cursor]!;
    for (final entry in revision.changes.entries) {
      if (!unresolved.remove(entry.key)) continue;
      final value = entry.value.after;
      if (value != null) baseline[entry.key] = value;
    }
    cursor = revision.first;
  }
  return compareWikiSnapshots(
    baseline,
    ours.store.relations,
    theirs.store.relations,
    a,
    b,
    usedSnapshot: false,
    changedIds: changed,
    transactions: [
      for (final graph in [left, right])
        for (final e in graph.entries)
          if (!common.contains(e.key) && e.value.nonce.startsWith('group:'))
            e.value.changes.keys,
    ],
  );
}
