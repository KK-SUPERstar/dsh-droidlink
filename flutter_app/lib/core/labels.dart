/// 权限档位在手机端的短文案：与电脑端同一份档位值，只收窄显示名称。
/// 「工作区内修改」在窄屏胶囊和选项里偏长，手机端统一显示为「工作区内」。
String permissionLabel(String name) {
  switch (name) {
    case '工作区内修改':
      return '工作区内';
    default:
      return name;
  }
}
