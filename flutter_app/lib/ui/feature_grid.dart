import 'package:flutter/material.dart';

import 'feature_item.dart';

/// 一个功能入口的声明：图标 + 标题 + 可选的不可用原因。
class FeatureAppSpec {
  final String id;
  final String title;
  final IconData icon;
  final Color color;
  final String? unavailableReason;

  const FeatureAppSpec({
    required this.id,
    required this.title,
    required this.icon,
    required this.color,
    this.unavailableReason,
  });

  bool get available => unavailableReason == null;
}

/// 全部功能入口（首页宫格与「更多」页共用同一份数据）。
const List<FeatureAppSpec> kFeatureApps = [
  FeatureAppSpec(
    id: 'library',
    title: '资料空间',
    icon: Icons.folder_rounded,
    color: Color(0xFFF4B740),
  ),
  FeatureAppSpec(
    id: 'uploads',
    title: '已上传文件',
    icon: Icons.attach_file_rounded,
    color: Color(0xFF6B7A99),
  ),
  FeatureAppSpec(
    id: 'projects',
    title: '项目',
    icon: Icons.folder_rounded,
    color: Color(0xFF2F9BEF),
  ),
  FeatureAppSpec(
    id: 'images',
    title: '图像',
    icon: Icons.photo_library_rounded,
    color: Color(0xFF43A5F5),
    unavailableReason: '暂不支持',
  ),
  FeatureAppSpec(
    id: 'scheduled',
    title: '已安排',
    icon: Icons.schedule_rounded,
    color: Color(0xFF7C4DFF),
  ),
  FeatureAppSpec(
    id: 'codex',
    title: 'Code',
    icon: Icons.code_rounded,
    color: Color(0xFF4D6BFE),
  ),
  FeatureAppSpec(
    id: 'plugin',
    title: '插件',
    icon: Icons.extension_rounded,
    color: Color(0xFF27C7B8),
  ),
  FeatureAppSpec(
    id: 'custom',
    title: '自定义',
    icon: Icons.tune_rounded,
    color: Color(0xFF9B59F5),
  ),
];

/// 功能宫格：两列，只画「图标 + 标题」，无状态标签、无说明文案。
class FeatureGrid extends StatelessWidget {
  final void Function(FeatureAppSpec app) onApp;

  const FeatureGrid({super.key, required this.onApp});

  @override
  Widget build(BuildContext context) {
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 12,
      crossAxisSpacing: 12,
      childAspectRatio: 1.9,
      children: [
        for (final app in kFeatureApps)
          FeatureItem(
            key: ValueKey('gpt-app-${app.id}'),
            title: app.title,
            icon: app.icon,
            color: app.color,
            onTap: () => onApp(app),
          ),
      ],
    );
  }
}
