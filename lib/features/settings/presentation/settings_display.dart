part of 'settings_center_page.dart';

class _DisplaySettings extends ConsumerStatefulWidget {
  const _DisplaySettings();
  @override
  ConsumerState<_DisplaySettings> createState() => _DisplaySettingsState();
}

class _DisplaySettingsState extends ConsumerState<_DisplaySettings> {
  bool _saving = false;
  String? _chart;
  bool _failed = false;
  @override
  void initState() {
    super.initState();
    _loadChart();
  }

  Future<void> _loadChart() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (mounted) {
        setState(
          () => _chart =
              prefs.getString(PreferencesKeys.defaultChartType) == 'pie'
              ? 'pie'
              : 'bar',
        );
      }
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<void> _save(Future<void> Function() save, VoidCallback apply) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await save();
      if (mounted) apply();
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('设置保存失败，请重试')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _options<T>(
    String label,
    T selected,
    Map<T, String> options,
    ValueChanged<T> change,
  ) {
    return Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              for (final e in options.entries)
                ChoiceChip(
                  label: Text(
                    e.value,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: e.key == selected
                          ? Theme.of(context).colorScheme.onPrimaryContainer
                          : Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  selectedColor: Theme.of(context).colorScheme.primaryContainer,
                  backgroundColor: Theme.of(
                    context,
                  ).colorScheme.surfaceContainer,
                  checkmarkColor: Theme.of(
                    context,
                  ).colorScheme.onPrimaryContainer,
                  selected: e.key == selected,
                  onSelected: _saving
                      ? null
                      : (chosen) {
                          if (chosen) change(e.key);
                        },
                ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      AccountGroup(
        heading: '本机显示',
        children: [
          _options(
            '显示模式',
            ref.watch(themeModeProvider),
            const {
              ThemeMode.light: '浅色',
              ThemeMode.dark: '深色',
              ThemeMode.system: '跟随系统',
            },
            (v) => _save(
              () => DisplayPrefs.saveThemeMode(v),
              () => ref.read(themeModeProvider.notifier).state = v,
            ),
          ),
          _options(
            '字体大小',
            ref.watch(textScaleProvider),
            {0.9: '小', 1.0: '标准', 1.15: '大', 1.3: '特大'},
            (v) => _save(
              () => DisplayPrefs.saveTextScale(v),
              () => ref.read(textScaleProvider.notifier).state = v,
            ),
          ),
        ],
      ),
      const SizedBox(height: 16),
      AccountGroup(
        heading: '统计偏好',
        children: [
          if (_chart != null)
            _options<String>(
              '默认图表类型',
              _chart!,
              const {'bar': '柱状图', 'pie': '饼图'},
              (v) => _save(
                () async {
                  final prefs = await SharedPreferences.getInstance();
                  await persistPreference(
                    prefs,
                    () => prefs.setString(PreferencesKeys.defaultChartType, v),
                  );
                },
                () {
                  _chart = v;
                  ref.read(chartTypeProvider.notifier).state = v;
                },
              ),
            )
          else if (_failed)
            TextButton(onPressed: _loadChart, child: const Text('读取默认图表失败，重试'))
          else
            const ListTile(title: Text('正在读取默认图表…')),
        ],
      ),
    ],
  );
}
