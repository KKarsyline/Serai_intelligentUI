//
//  Copyright (c) Microsoft Corporation. All rights reserved.
//  Licensed under the MIT License. See LICENSE in the project root for license information.
//

import Markdown

/// The built-in `MarkdownParser` implementation.
public final class MarkdownParserImpl: MarkdownParser {

  private let rewriters: [MarkupPostParsingRewriter] = [
    PartialStrongMarkupPostParsingRewriter(),
    PartialTableMarkupPostParsingRewriter()
  ]

  private let imageBlockRewriter = ImageBlockMarkupPostParsingRewriter()

  private let latexPreprocessor: LaTexPreProcessor

  /// Create a new parser instance using the default LaTeX preprocessor.
  public init() {
    self.latexPreprocessor = LaTexPreProcessorImpl()
  }

  /// Parse `text` into a `MarkdownParseResult`. See `MarkdownParser.parse(text:option:)`.
  public func parse(text: String, option: MarkdownParseOption) async -> MarkdownParseResult {
    parseSync(text: text, option: option)
  }

  /// Synchronously parse `text` into a `MarkdownParseResult`.
  public func parseSync(text: String, option: MarkdownParseOption) -> MarkdownParseResult {
    let targetString = latexPreprocessor.process(input: text, matchingRules: option.latexMatchingRules)

    var result: MarkdownParseResult = MarkdownParseResult(
      document: Document(parsing: targetString),
      speculativeRewritten: false
    )

    if option.speculativeRewrite {
      for rewriter in rewriters {
        if let rewrittenDoc = rewriter.rewriteIfApplicable(document: result.document) {
          result = MarkdownParseResult(document: rewrittenDoc, speculativeRewritten: true)
        }
      }
    }

    if option.imageSupport {
      if let rewrittenDoc = imageBlockRewriter.rewriteIfApplicable(document: result.document) {
        result = MarkdownParseResult(
          document: rewrittenDoc,
          speculativeRewritten: result.speculativeRewritten
        )
      }
    }
    return result
  }

  /// Synchronously parse `text` with all optional rewrites disabled.
  public func parseSync(text: String) -> Document {
    parseSync(text: text, option: .init(speculativeRewrite: false)).document
  }

  /// Synchronously parse `text` and produce a renderable document.
  public func parseSync(text: String, config: MarkdownRenderConfig) -> RenderableDocument {
    let document = parseSync(
      text: text,
      option: .init(speculativeRewrite: false, imageSupport: config.imageConfig.enabled)
    ).document
    return RenderableDocument(syncDocument: document, config: config)
  }
}
