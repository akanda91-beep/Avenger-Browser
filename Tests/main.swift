import Foundation

for text in ["", "localhost", "user@example.test", "https://example.test/?code=QA_ONLY",
             "example.test", "token=abc", "abc123", String(repeating: "a", count: 65536)] {
    precondition(!AvPolicy.suggests(text))
}
precondition(AvPolicy.suggests("café recipes"))
for text in ["", "  ", "https://", "bad host", "https://user:pass@example.test",
             "file:///tmp", "https://example.test:99999", String(repeating: "a", count: 65536)] {
    precondition(AvPolicy.favorite(text) == nil)
}
precondition(AvPolicy.favorite(" m.example.test/path ") == "https://m.example.test/path")
precondition(AvPolicy.favorite("https://example.test/?a=b&c=d") != nil)
precondition(AvPolicy.completeRange("bytes 100-199/200", offset: 100, length: 100) == 200)
precondition(AvPolicy.completeRange("bytes 100-199/200", offset: 100, length: -1) == 200)
precondition(AvPolicy.completeRange("bytes 100-199/200", offset: 100, length: 99) == nil)
for value in ["bytes */200", "bytes 50-199/200", "bytes 100-198/200",
              "bytes 100-199/*", "", "bytes 100-199/100"] {
    precondition(AvPolicy.completeRange(value, offset: 100, length: 100) == nil)
}
print("Browser policy checks passed")
