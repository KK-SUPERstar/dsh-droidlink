import 'package:flutter/material.dart';

/// 功能宫格单项：图标 + 标题，只此两样。
///
/// 不挂状态标签（「已接入 / 未接入」）、不挂说明文案——「更多」页是纯功能入口，
/// 不可用功能的说明在点开那一刻才给（见调用方的不可用弹窗）。
class FeatureItem extends StatelessWidget {
  final String title;
  final IconData icon;
  final Color color;
  final VoidCallback? onTap;

  const FeatureItem({
    super.key,
    required this.title,
    required this.icon,
    required this.color,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Material(
      color: dark ? const Color(0xFF1C1F25) : Colors.white,
      borderRadius: BorderRadius.circular(20),
      elevation: 0,
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 16, 12, 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(20),
            border: Border.all(
              color: dark
                  ? const Color(0xFF2A2D34)
                  : const Color(0xFFECECEC),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(icon, size: 26, color: color),
              const SizedBox(height: 10),
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: dark ? Colors.white : const Color(0xFF151515),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
