// Record shape normalisation. Internal: not exported from the public barrel.

/// A record's top-level `data`, `acl` or `included` as a map, whatever JSON shape it came in.
///
/// PHP encodes an array whose keys are exactly `0..n-1` as a JSON list, so Core sends `[]`
/// for a record whose fields are all hidden from the caller, and `["a","b"]` for one whose
/// keys are `"0"`, `"1"`. The `as Map?` cast this replaces threw a `TypeError` on both, which
/// escaped as a non-`MoziaError` and failed a whole `query()` page for one such row.
///
/// - a map: the same entries, keys as strings;
/// - a list: keyed by index (`["a","b"]` -> `{"0":"a","1":"b"}`), so no value is lost;
/// - anything else (null, a scalar Core never sends): an empty map.
///
/// Only the top level: values inside `data` are user content, and a nested `[]` may have
/// been stored as `{}`, so they are passed through untouched.
Map<String, dynamic> asObject(Object? value) {
  if (value is Map) {
    return value.map((key, item) => MapEntry(key.toString(), item));
  }
  if (value is List) {
    return <String, dynamic>{
      for (var i = 0; i < value.length; i++) '$i': value[i],
    };
  }
  return <String, dynamic>{};
}

/// [asObject] for a member whose absence means something (`acl` not disclosed, nothing
/// `included`): absent or null stays null.
Map<String, dynamic>? asObjectOrNull(Object? value) =>
    value == null ? null : asObject(value);

/// A record's `included`, keyed by relation field: each value is an entry, null, or a
/// many-mode list of entries (which stays a list). Each entry's `data` goes through
/// [asObject], since related records carry the same filtered `data` as any record; an
/// absent or null `data` becomes an empty map.
Map<String, dynamic>? normalizeIncluded(Object? value) {
  final included = asObjectOrNull(value);
  if (included == null) {
    return null;
  }
  return included.map((field, item) => MapEntry(field, _entriesWithData(item)));
}

/// An entry, null, or a many-mode list of entries, which stays a list.
Object? _entriesWithData(Object? value) =>
    value is List ? value.map(_entryWithData).toList() : _entryWithData(value);

Object? _entryWithData(Object? entry) {
  if (entry is! Map || entry['data'] is Map) {
    return entry;
  }
  return <String, dynamic>{
    ...asObject(entry),
    'data': asObject(entry['data']),
  };
}
