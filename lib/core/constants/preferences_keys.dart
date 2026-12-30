/// SharedPreferences 键常量集中定义。
///
/// 散落的字面量在改名时容易漏改；集中定义后改键只需改这里，
/// 并配合一次性的键迁移。
class PreferencesKeys {
  PreferencesKeys._();

  /// 统计页默认图表类型。取值 'bar' | 'pie'。
  static const String defaultChartType = 'default_chart_type';
}
