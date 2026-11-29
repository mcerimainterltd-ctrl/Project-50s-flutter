// XAME_TRANSLATE_V1
const Set<String> kTranslateAllowedIds = {'058476230554', '058490926344'};

bool translateEnabledFor(String? xameId) =>
    xameId != null && kTranslateAllowedIds.contains(xameId);
