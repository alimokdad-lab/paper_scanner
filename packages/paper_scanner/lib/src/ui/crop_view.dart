
import 'dart:io';

import 'package:flutter/material.dart';

import '../paper_scanner_controller.dart';
import '../paper_scanner_style.dart';

/// Shows the automatically cropped and processed document preview.
class CropView extends StatelessWidget {
  const CropView({
    super.key,
    required this.controller,
    required this.style,
    required this.onKeep,
    required this.onRetake,
  });

  final PaperScannerController controller;
  final PaperScannerStyle style;
  final VoidCallback onKeep;
  final VoidCallback onRetake;

  @override
  Widget build(BuildContext context) {
    final labels = style.labelsFor(context);

    return AnimatedBuilder(
      animation: controller,
      builder: (context, _) {
        final draft = controller.draft;

        return Stack(
          fit: StackFit.expand,
          children: [
            Container(
              color: Colors.black,
              child: draft == null
                  ? Center(
                      child: CircularProgressIndicator(
                        color: style.accentColor,
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 60,
                      ),
                      child: Image.file(
                        File(draft.processedPath),
                        fit: BoxFit.contain,
                        width: double.infinity,
                        errorBuilder: (context, error, stackTrace) {
                          return Center(
                            child: Text(
                              'Unable to display processed image',
                              style: TextStyle(
                                color: style.onAccentColor,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
            ),

            if (style.cropActionsBuilder != null)
              style.cropActionsBuilder!(
                context,
                controller,
                style,
                onRetake,
                onKeep,
              )
            else
              Positioned(
                top: 0,
                left: 0,
                right: 0,
                child: SafeArea(
                  bottom: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        _buildCropAction(
                          context,
                          label: labels.retake,
                          primary: false,
                          busy: controller.busy,
                          onTap: controller.busy ? null : onRetake,
                        ),
                        _buildCropAction(
                          context,
                          label: labels.keep,
                          primary: true,
                          busy: controller.busy,
                          onTap: controller.busy ? null : onKeep,
                        ),
                      ],
                    ),
                  ),
                ),
              ),

            if (controller.busy)
              Positioned.fill(
                child: Container(
                  color: Colors.black26,
                  child: Center(
                    child: CircularProgressIndicator(
                      color: style.accentColor,
                    ),
                  ),
                ),
              ),

            if (controller.error != null)
              Positioned(
                left: 16,
                right: 16,
                bottom: 20,
                child: SafeArea(
                  child: Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: Colors.red.shade800,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      controller.error!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _buildCropAction(
    BuildContext context, {
    required String label,
    required bool primary,
    required bool busy,
    required VoidCallback? onTap,
  }) {
    final builder = style.cropActionButtonBuilder;

    if (builder != null) {
      return builder(
        context,
        label,
        onTap,
        primary,
        busy,
        style,
      );
    }

    return _Pill(
      key: Key(
        primary
            ? 'paper_scanner_keep_button'
            : 'paper_scanner_retake_button',
      ),
      label: label,
      background: primary
          ? style.accentColor
          : style.onAccentColor,
      foreground: primary
          ? style.onAccentColor
          : style.accentColor,
      borderColor: primary ? const Color(0xFF979797) : null,
      busy: busy,
      textStyle: style.cropActionTextStyle,
      onTap: onTap,
    );
  }
}

/// Rounded action button.
class _Pill extends StatelessWidget {
  const _Pill({
    super.key,
    required this.label,
    required this.background,
    required this.foreground,
    required this.onTap,
    this.borderColor,
    this.busy = false,
    this.textStyle,
  });

  final String label;
  final Color background;
  final Color foreground;
  final Color? borderColor;
  final bool busy;
  final TextStyle? textStyle;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Opacity(
        opacity: onTap == null ? 0.6 : 1,
        child: Container(
          constraints: const BoxConstraints(
            minWidth: 73,
            minHeight: 44,
          ),
          padding: const EdgeInsets.symmetric(
            horizontal: 22,
            vertical: 11,
          ),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.circular(35),
            border: borderColor != null
                ? Border.all(color: borderColor!)
                : null,
          ),
          child: busy
              ? SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: foreground,
                  ),
                )
              : Text(
                  label,
                  style: textStyle ??
                      TextStyle(
                        color: foreground,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                ),
        ),
      ),
    );
  }
}
