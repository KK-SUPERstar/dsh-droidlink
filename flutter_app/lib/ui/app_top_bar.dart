import 'package:flutter/material.dart';

/// 三个主页面（首页 / 对话 / 更多）共用的顶部栏尺寸：
/// 导航、设置等按钮统一 44×44、图标 22、左右各留 12，保证位置与大小一致。
const double kAppTopBarHeight = 48;
const double kAppTopButtonSize = 44;
const double kAppTopIconSize = 22;
const double kAppTopHorizontalPadding = 12;

class AppTopButton extends StatelessWidget {
  final IconData? icon;
  final Widget? child;
  final String tooltip;
  final VoidCallback? onPressed;

  const AppTopButton({
    super.key,
    this.icon,
    this.child,
    required this.tooltip,
    this.onPressed,
  }) : assert(icon != null || child != null);

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final fg = dark ? Colors.white : const Color(0xFF1A1A1A);
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      padding: EdgeInsets.zero,
      constraints: const BoxConstraints.tightFor(
        width: kAppTopButtonSize,
        height: kAppTopButtonSize,
      ),
      visualDensity: VisualDensity.standard,
      icon: child == null
          ? Icon(icon, size: kAppTopIconSize, color: fg)
          : IconTheme.merge(
              data: IconThemeData(color: fg),
              child: child!,
            ),
    );
  }
}

/// 统一顶部栏：左导航、可选标题、右侧动作按钮（设置固定在最右）。
class AppTopBar extends StatelessWidget {
  final VoidCallback? onMenu;
  final Key? menuKey;
  final Widget? title;
  final bool centerTitle;
  final List<Widget> actions;

  const AppTopBar({
    super.key,
    this.onMenu,
    this.menuKey,
    this.title,
    this.centerTitle = false,
    this.actions = const [],
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: kAppTopBarHeight,
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: kAppTopHorizontalPadding,
        ),
        child: Row(
          children: [
            if (onMenu != null)
              AppTopButton(
                key: menuKey,
                icon: Icons.menu,
                tooltip: '打开导航',
                onPressed: onMenu,
              )
            else
              const SizedBox(width: kAppTopButtonSize),
            Expanded(
              child: title == null
                  ? const SizedBox.shrink()
                  : Align(
                      alignment: centerTitle
                          ? Alignment.center
                          : Alignment.centerLeft,
                      child: title,
                    ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}