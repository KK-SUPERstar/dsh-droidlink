import 'package:flutter/material.dart';

import 'app_top_bar.dart';
import 'feature_grid.dart';
import 'webview_page.dart';

/// 「更多」页：纯功能入口宫格。
///
/// 2026-12-27 结构调整：去掉顶部说明文字、底部提示、「已接入 / 未接入」状态标签
/// 与「点开看为什么」占位引导——只留干净的「图标 + 标题」宫格；不可用功能的
/// 说明在点开那一刻由调用方弹窗给出。深色/浅色沿用现有配色，减少装饰。
class MorePage extends StatelessWidget {
  final VoidCallback onMenu;
  final VoidCallback onSettings;
  final void Function(FeatureAppSpec app) onApp;

  const MorePage({
    super.key,
    required this.onMenu,
    required this.onSettings,
    required this.onApp,
  });

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      child: Column(
        children: [
          AppTopBar(
            menuKey: const ValueKey('gpt-more-menu'),
            onMenu: onMenu,
            centerTitle: true,
            title: const Text(
              '更多',
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700),
            ),
            actions: [
              AppTopButton(
                icon: Icons.settings_outlined,
                tooltip: '设置',
                onPressed: onSettings,
              ),
            ],
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
              child: Column(
                children: [
                  FeatureGrid(onApp: onApp),
                  const SizedBox(height: 16),
                  _AboutAuthorTile(
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const AuthorWebPage()),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _AboutAuthorTile extends StatelessWidget {
  final VoidCallback onTap;

  const _AboutAuthorTile({required this.onTap});

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? Colors.white : const Color(0xFF1A1A1A);
    return Material(
      color: dark ? const Color(0xFF1D2027) : const Color(0xFFF5F5F7),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        key: const ValueKey('more-about-author'),
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(Icons.person_outline_rounded, size: 20, color: fg),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '关于作者',
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: fg,
                  ),
                ),
              ),
              Text(
                'iace.pw',
                style: TextStyle(
                  fontSize: 12,
                  color: dark ? Colors.white60 : const Color(0xFF6B7280),
                ),
              ),
              const SizedBox(width: 2),
              Icon(
                Icons.chevron_right_rounded,
                size: 18,
                color: dark ? Colors.white54 : const Color(0xFF9CA3AF),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
