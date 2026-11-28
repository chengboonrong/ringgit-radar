import 'package:flutter/material.dart';

import '../../app/theme.dart';
import '../api/api_client.dart';

/// 16:9 art from the store's image server. Grey first, then a fade in. Decorative: the title carries the meaning.
///
/// That server sends no CORS header, so the picture is rendered as a plain <img> element.
class ArtImage extends StatelessWidget {
  const ArtImage({super.key, required this.hash, this.fit = BoxFit.cover});

  final String hash;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final grey = ColoredBox(color: context.tokens.skeleton, child: const SizedBox.expand());
    if (hash.isEmpty) return grey;
    return ExcludeSemantics(
      child: Stack(
        fit: StackFit.expand,
        children: [
          grey,
          Image.network(
            imageUrl(hash),
            fit: fit,
            webHtmlElementStrategy: WebHtmlElementStrategy.prefer,
            gaplessPlayback: true,
            frameBuilder: (context, child, frame, sync) => AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: sync ? Duration.zero : const Duration(milliseconds: 240),
              curve: Curves.easeOutCubic,
              child: child,
            ),
            errorBuilder: (context, error, stack) => grey,
          ),
        ],
      ),
    );
  }
}
