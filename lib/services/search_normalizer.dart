String normalizeSearchText(String value) {
  var normalized = value.toLowerCase();
  const accentGroups = {
    'a': 'áàảãạăắằẳẵặâấầẩẫậ',
    'e': 'éèẻẽẹêếềểễệ',
    'i': 'íìỉĩị',
    'o': 'óòỏõọôốồổỗộơớờởỡợ',
    'u': 'úùủũụưứừửữự',
    'y': 'ýỳỷỹỵ',
    'd': 'đ',
  };
  for (final entry in accentGroups.entries) {
    for (final character in entry.value.split('')) {
      normalized = normalized.replaceAll(character, entry.key);
    }
  }
  return normalized.replaceAll(RegExp(r'\s+'), ' ').trim();
}
