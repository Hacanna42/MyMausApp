import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../app_language.dart';
import 'transfer.dart';

enum DocumentPreview { pdf, markdown, text }

DocumentPreview? previewFor(String name, String? mime) {
  final extension = name.toLowerCase().split('.').last;
  if (mime == 'application/pdf' || extension == 'pdf') {
    return DocumentPreview.pdf;
  }
  if (mime == 'text/markdown' || extension == 'md' || extension == 'markdown') {
    return DocumentPreview.markdown;
  }
  if (mime?.startsWith('text/') == true ||
      const {
        'txt',
        'csv',
        'tsv',
        'json',
        'xml',
        'html',
        'log',
        'yaml',
        'yml',
      }.contains(extension) ||
      mime == 'application/json') {
    return DocumentPreview.text;
  }
  return null;
}

class DocumentPreviewPage extends StatelessWidget {
  const DocumentPreviewPage({
    super.key,
    required this.file,
    required this.format,
    required this.save,
    required this.share,
  });

  final Download file;
  final DocumentPreview format;
  final VoidCallback save;
  final VoidCallback share;

  @override
  Widget build(BuildContext context) {
    final isPdf = format == DocumentPreview.pdf;
    final bytes = file.bytes;
    final text = isPdf
        ? null
        : utf8.decode(bytes.take(512 * 1024).toList(), allowMalformed: true);
    return Scaffold(
      appBar: AppBar(
        title: Text(file.name),
        actions: [
          IconButton(
            onPressed: save,
            tooltip: tr('원본 저장', 'Save original'),
            icon: const Icon(Icons.download_outlined),
          ),
          IconButton(
            onPressed: share,
            tooltip: tr('원본 공유', 'Share original'),
            icon: const Icon(Icons.share_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: isPdf
            ? _PdfPages(file: file)
            : SelectionArea(
                child: ListView(
                  padding: const EdgeInsets.all(18),
                  children: [
                    if (format == DocumentPreview.markdown)
                      MarkdownBody(
                        data: text!,
                        imageBuilder: (_, _, _) => const SizedBox.shrink(),
                      )
                    else
                      Text(
                        text!,
                        style: const TextStyle(fontFamily: 'monospace'),
                      ),
                    if (bytes.length > 512 * 1024)
                      Text(
                        tr(
                          '문서의 앞부분만 보여요. 전체 내용을 보려면 원본을 저장하세요.',
                          'This preview shows the start of the document. Save the original to read the rest.',
                        ),
                      ),
                  ],
                ),
              ),
      ),
    );
  }
}

class _PdfPages extends StatefulWidget {
  const _PdfPages({required this.file});

  final Download file;

  @override
  State<_PdfPages> createState() => _PdfPagesState();
}

class _PdfPagesState extends State<_PdfPages> {
  static const _documents = MethodChannel('mymaus/documents');
  late final Future<({File file, int pages})> _pdf = _open();
  int _page = 0;

  Future<({File file, int pages})> _open() async {
    final cache = await getTemporaryDirectory();
    final directory = await cache.createTemp('mymaus-preview-');
    try {
      final file = await File(
        '${directory.path}/document.pdf',
      ).writeAsBytes(widget.file.bytes);
      final pages =
          await _documents.invokeMethod<int>('count', {'path': file.path}) ?? 0;
      if (pages < 1) {
        throw FormatException(tr('빈 PDF예요.', 'This PDF is empty.'));
      }
      return (file: file, pages: pages);
    } catch (_) {
      await directory.delete(recursive: true);
      rethrow;
    }
  }

  @override
  void dispose() {
    unawaited(
      _pdf
          .then((pdf) async {
            await pdf.file.parent.delete(recursive: true);
          })
          .catchError((Object _) {}),
    );
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _pdf,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Center(
          child: Text(tr('PDF를 미리 볼 수 없어요.', "Can't preview this PDF.")),
        );
      }
      final pdf = snapshot.data;
      if (pdf == null) return const Center(child: CircularProgressIndicator());
      return Column(
        children: [
          Expanded(
            child: _PdfPage(key: ValueKey(_page), file: pdf.file, page: _page),
          ),
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              IconButton(
                tooltip: tr('이전 페이지', 'Previous page'),
                onPressed: _page == 0 ? null : () => setState(() => _page--),
                icon: const Icon(Icons.chevron_left),
              ),
              Text('${_page + 1} / ${pdf.pages}'),
              IconButton(
                tooltip: tr('다음 페이지', 'Next page'),
                onPressed: _page + 1 == pdf.pages
                    ? null
                    : () => setState(() => _page++),
                icon: const Icon(Icons.chevron_right),
              ),
            ],
          ),
        ],
      );
    },
  );
}

class _PdfPage extends StatefulWidget {
  const _PdfPage({super.key, required this.file, required this.page});

  final File file;
  final int page;

  @override
  State<_PdfPage> createState() => _PdfPageState();
}

class _PdfPageState extends State<_PdfPage> {
  late final _image = _PdfPagesState._documents.invokeMethod<Uint8List>(
    'render',
    {'path': widget.file.path, 'page': widget.page},
  );

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _image,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Center(
          child: Text(tr('페이지를 그릴 수 없어요.', "Can't show this page.")),
        );
      }
      final bytes = snapshot.data;
      if (bytes == null) {
        return const Center(child: CircularProgressIndicator());
      }
      return InteractiveViewer(
        maxScale: 5,
        child: Center(child: Image.memory(bytes, fit: BoxFit.contain)),
      );
    },
  );
}
