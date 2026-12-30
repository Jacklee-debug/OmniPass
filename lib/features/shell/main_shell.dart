/// 四个主 Tab 的容器：底栏点按 + 左右滑动都能切换。
///
/// 为什么不用四条路由各建一个 Scaffold：
/// 滑动切换要求四页同时驻留（PageView），路由那套是「一次只挂一页」。
/// 这里保留四个入口路径（/'、/assets、/statistics、/settings），
/// 每条都指向同一个 MainShell，只是初始页不同；滑动手势只改当前页，
/// 不来回改 URL，避免重建导致页面跳动。
library;

import 'package:flutter/material.dart';

import '../../features/asset/presentation/asset_list_page.dart';
import '../../features/home/presentation/home_page.dart';
import '../../features/settings/presentation/settings_page.dart';
import '../../features/statistics/presentation/statistics_page.dart';

class MainShell extends StatefulWidget {
  const MainShell({super.key, this.initialIndex = 0});

  final int initialIndex;

  @override
  State<MainShell> createState() => _MainShellState();
}

class _MainShellState extends State<MainShell> {
  late final PageController _controller = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;

  @override
  void didUpdateWidget(covariant MainShell oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 直接切换主路由时 Navigator 可能复用当前容器。initialPage 仅在首次
    // 挂载时生效，主题刷新等同一路由的重建则必须保留手动选择的页。
    final target = widget.initialIndex;
    if (oldWidget.initialIndex == target) return;
    _index = target;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && widget.initialIndex == target && _controller.hasClients) {
        _controller.jumpToPage(target);
      }
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _goTo(int index) {
    if (index == _index) return;
    setState(() => _index = index);
    _controller.animateToPage(
      index,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: PageView(
        controller: _controller,
        // 到两端不越界：首页再往右、账户再往左就是橡皮筋回弹。
        onPageChanged: (index) => setState(() => _index = index),
        children: [
          HomePage(openAccount: () => _goTo(3)),
          AssetListPage(openAccount: () => _goTo(3)),
          const StatisticsPage(),
          const SettingsPage(),
        ],
      ),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _index,
        onTap: _goTo,
        type: BottomNavigationBarType.fixed,
        items: const [
          BottomNavigationBarItem(
            icon: Icon(Icons.dashboard_outlined),
            activeIcon: Icon(Icons.dashboard),
            label: '首页',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.inventory_2_outlined),
            activeIcon: Icon(Icons.inventory_2),
            label: '权益',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.bar_chart_outlined),
            activeIcon: Icon(Icons.bar_chart),
            label: '统计',
          ),
          BottomNavigationBarItem(
            icon: Icon(Icons.person_outline),
            activeIcon: Icon(Icons.person),
            label: '账户',
          ),
        ],
      ),
    );
  }
}
