# Keys

**वाइब कोडिंग और AI कोडिंग एजेंट्स (Claude Code, Codex, Antigravity) के लिए एक सुरक्षित macOS Keychain वॉल्ट।**

[English](../../README.md) · [简体中文](README.zh-CN.md) · [日本語](README.ja.md) · [한국어](README.ko.md) · [Español](README.es.md) · [हिन्दी](README.hi.md) · [Português](README.pt-BR.md) · [Deutsch](README.de.md) · [Français](README.fr.md)

हर रिपॉज़िटरी में बिखरी `.env` फ़ाइलों और `~/.zshrc` से कीज़ लीक होने की समस्या खत्म करें। **Keys** सभी API keys को macOS Keychain में रखता है, हर प्रोजेक्ट की अनुमति अलग तय करता है, और AI एजेंट्स को **बिना असली की दिखाए** MCP या CLI से कमांड चलाने देता है।

## मुख्य विशेषताएँ

- **एक ही Keychain वॉल्ट:** की और प्रोजेक्ट नियम दोनों `com.sanil.keys.vault` में सुरक्षित रहते हैं।
- **डुप्लीकेट की मर्जिंग (`fp:...` फिंगरप्रिंट):** अलग-अलग रिपॉज़िटरी में एक जैसी वैल्यू वाली कीज़ अपने-आप एक ही की में मर्ज होकर मल्टी-रेपो एक्सेस पाती हैं।
- **AI एजेंट्स के लिए सुरक्षित MCP + CLI:** इन-ऐप HTTP MCP (`http://127.0.0.1:27182/mcp`) और `keys mcp` (stdio) सपोर्ट, ऑटोमैटिक आउटपुट मास्किंग के साथ।
- **Touch ID अनुमति:** की जोड़ने, इम्पोर्ट करने, देखने या हटाने के लिए Touch ID या macOS पासवर्ड ज़रूरी है।
- **कॉपी स्कैनर और क्लीनअप:** `.env`, एजेंट लॉग्स और `git log` में बची कॉपियाँ ढूँढकर साफ़ करता है।

## त्वरित शुरुआत

```bash
git clone https://github.com/sanil-23/keys.git
cd keys
./scripts/build-app.sh
./scripts/install.sh
open /Applications/Keys.app
```

## Issue और Pull Request

आप **हिन्दी** में भी बेझिझक Issue और Pull Request खोल सकते हैं!
- **Issue खोलें:** [Issue टेम्पलेट्स](https://github.com/sanil-23/keys/issues/new/choose)
- **PR खोलें:** [CONTRIBUTING.md](../../CONTRIBUTING.md)

[Apache License 2.0](../../LICENSE) के अंतर्गत ओपन-सोर्स।
