import 'package:flutter/material.dart';

import '../core/avatar_color.dart';
import '../core/theme.dart';

class OnlineDot extends StatelessWidget {
  const OnlineDot({
    super.key,
    required this.online,
    this.size = 12,
  });

  final bool online;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: online ? kOnlineGreen : kOfflineGrey,
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white, width: size * 0.18),
      ),
    );
  }
}

class AppAvatar extends StatelessWidget {
  const AppAvatar({
    super.key,
    required this.name,
    required this.colorHex,
    this.size = 48,
    this.online,
    this.group = false,
  });

  final String name;
  final String colorHex;
  final double size;

  /// null 表示不显示在线点。
  final bool? online;
  final bool group;

  @override
  Widget build(BuildContext context) {
    final background = colorFromHex(colorHex);
    return SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Container(
            width: size,
            height: size,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: background,
              shape: BoxShape.circle,
            ),
            child: group
                ? Icon(
                    Icons.groups_rounded,
                    color: Colors.white,
                    size: size * 0.5,
                  )
                : Text(
                    avatarInitial(name),
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: size * 0.4,
                      fontWeight: FontWeight.w600,
                      height: 1,
                    ),
                  ),
          ),
          if (online != null)
            Positioned(
              right: 0,
              bottom: 0,
              child: OnlineDot(online: online!, size: size * 0.28),
            ),
        ],
      ),
    );
  }
}
