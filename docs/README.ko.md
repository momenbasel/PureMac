<p align="center">
  <img src="../screenshots/l10n/ko-overview.png" alt="PureMac 한국어 개요 화면" width="700">
</p>

<p align="center">
  <a href="../README.md">English</a> |
  <a href="README.ar.md">العربية</a> |
  <a href="README.es.md">Español</a> |
  <a href="README.ja.md">日本語</a> |
  <b>한국어</b> |
  <a href="README.pt-BR.md">Português (Brasil)</a> |
  <a href="README.zh-Hans.md">简体中文</a> |
  <a href="README.zh-Hant.md">繁體中文</a>
</p>

<h1 align="center">PureMac</h1>

<p align="center">
  <b>PureMac은 macOS용 무료 오픈 소스 정리 도구입니다.</b><br>
  앱을 제거하고 잔여 파일과 캐시를 정리해 저장 공간을 확보하세요.<br>
  구독이 필요 없으며 사용 통계를 수집하지 않습니다.
</p>

<p align="center">
  <a href="https://github.com/momenbasel/PureMac/releases/latest"><img src="https://img.shields.io/github/v/release/momenbasel/PureMac?style=flat-square&label=%EB%8B%A4%EC%9A%B4%EB%A1%9C%EB%93%9C" alt="최신 버전"></a>
  <a href="https://github.com/momenbasel/PureMac/actions/workflows/build.yml"><img src="https://img.shields.io/github/actions/workflow/status/momenbasel/PureMac/build.yml?style=flat-square&label=%EB%B9%8C%EB%93%9C" alt="빌드 상태"></a>
  <img src="https://img.shields.io/badge/macOS-13.0+-blue?style=flat-square" alt="macOS 13.0+">
  <img src="https://img.shields.io/badge/Swift-5.9-orange?style=flat-square" alt="Swift 5.9">
  <a href="../LICENSE"><img src="https://img.shields.io/github/license/momenbasel/PureMac?style=flat-square" alt="MIT License"></a>
  <a href="https://github.com/momenbasel/PureMac/stargazers"><img src="https://img.shields.io/github/stars/momenbasel/PureMac?style=flat-square" alt="스타 수"></a>
  <a href="https://github.com/momenbasel/PureMac/releases"><img src="https://img.shields.io/github/downloads/momenbasel/PureMac/total?style=flat-square&label=%EB%88%84%EC%A0%81%20%EB%8B%A4%EC%9A%B4%EB%A1%9C%EB%93%9C&color=2f855a&cacheSeconds=3600" alt="누적 다운로드 수"></a>
</p>

<p align="center">
  <a href="#설치">설치</a> -
  <a href="#기능">기능</a> -
  <a href="#스크린샷">스크린샷</a> -
  <a href="#기여">기여</a>
</p>

---

## 설치

macOS 13 Ventura 이상에서 사용할 수 있습니다.

**[공식 배포판 v3.6.0](https://github.com/momenbasel/PureMac/releases/tag/v3.6.0)에는 한국어가 없습니다.** 한국어로 사용하려면 아래 절차에 따라 앱을 빌드하세요.

### 한국어 버전 빌드

1. Mac에 Xcode를 설치하세요.
2. 한국어 번역이 포함된 소스를 내려받으세요. `PureMac/ko.lproj` 폴더가 있어야 합니다.
3. 메뉴 막대에서 실행 중인 앱을 포함해 PureMac을 완전히 종료하세요.
4. 터미널에서 프로젝트 최상위 폴더로 이동하세요.
5. 다음 명령으로 앱을 빌드하고 실행하세요.

```bash
xcodebuild -project PureMac.xcodeproj -scheme PureMac -configuration Debug -derivedDataPath build CODE_SIGNING_ALLOWED=NO ONLY_ACTIVE_ARCH=YES build
open build/Build/Products/Debug/PureMac.app
```

이 명령은 서명하지 않은 테스트용 앱을 만듭니다. 기존 응용 프로그램 폴더의 앱은 그대로 유지합니다.

### 한국어 설정

1. 사이드바에서 **Settings**(설정)를 여세요.
2. **General → Language**(일반 → 언어)에서 **한국어**를 선택하세요.
3. **Relaunch Now**(지금 다시 시작)를 누르세요.

다시 시작 버튼이 없으면 PureMac을 종료하세요. 위의 `open` 명령으로 같은 앱을 다시 실행하세요.

Mac의 언어 설정을 따르려면 **시스템 기본값**을 선택하고 앱을 다시 실행하세요.
목록에 한국어가 없으면 실행한 앱의 경로를 확인하세요. 두 버전의 버전 번호가 같을 수 있습니다.

[한국어를 선택한 설정 화면 보기](../screenshots/l10n/ko-settings.png)

### 공식 배포판 설치

[GitHub 배포 페이지](https://github.com/momenbasel/PureMac/releases/latest)에서 디스크 이미지를 내려받으세요.
이미지를 열고 PureMac을 응용 프로그램 폴더로 옮기세요.
Homebrew를 사용한다면 다음 명령으로 설치할 수 있습니다.

```bash
brew install --cask puremac
```

## 기능

### 첫 검사와 정리

중요한 파일은 먼저 백업하세요. 영구 삭제한 파일은 휴지통에서 복구할 수 없습니다.

1. **개요**에서 **이 Mac 검사**를 선택하세요.
2. 검사 결과에서 파일 경로와 크기를 확인하세요.
3. 보관할 파일과 폴더의 선택을 해제하세요.
4. **선택 항목 검토**를 누르세요.
5. **제거 항목 검토**에서 전체 선택 목록과 각 항목의 처리 방법을 확인하세요.
6. 선택한 항목을 정리한 뒤 **정리 내역**에서 결과를 확인하세요.

검사 중에는 **개요**에서 현재 검사하는 항목과 진행률을 확인할 수 있습니다.
macOS에서 **동작 줄이기**를 켜도 진행률은 표시됩니다.
**검사 중지**를 누르면 검사를 마친 항목의 결과가 남습니다.
검색이나 필터로 숨긴 항목도 선택 상태를 유지합니다.
**모두 선택**을 눌러도 손 모양이 있는 항목은 선택되지 않습니다.
Mail에서 내려받은 첨부 파일은 개별적으로 선택하세요.

휴지통으로 옮긴 항목 중 일부에는 **되돌려 놓기**가 표시됩니다.
휴지통을 비우기 전에 이 버튼을 눌러 파일을 복원하세요.
원래 위치에 같은 이름의 파일이 있으면 PureMac은 두 파일을 그대로 둡니다.
**정리 내역 저장…** 버튼을 눌러 결과를 텍스트 파일에 저장할 수 있습니다.
다른 사람에게 내역을 보내기 전에 개인 정보가 담긴 경로를 지우세요.

### 정리할 항목 선택

- **앱 제거**에서 앱과 관련 파일의 경로를 확인하세요. 이름이 비슷한 다른 앱의 파일도 목록에 나올 수 있습니다.
  Finder에서 앱을 오른쪽 클릭한 뒤 **서비스 → PureMac으로 제거**를 선택해도 됩니다.
- **잔여 파일**에서는 삭제한 앱이 남긴 파일을 찾습니다. 다른 앱이 이 파일을 사용하는지 확인하세요.
- **저장 공간 탐색기**에서 폴더별 사용량과 검사하지 못한 위치를 확인하세요. macOS가 관리하는 제거 가능 공간은 정리 용량에서 제외합니다.
  [폴더 사용량 비교 방법](#폴더-사용량-비교)을 참고하세요.
- **중복 파일 찾기**는 빈 파일을 건너뛰고 내용이 같은 파일을 찾습니다. 각 그룹에서 사본 하나는 남겨 둡니다.
- **비슷한 사진**에서 사진을 비교하세요. Finder에서 사진의 위치를 열 수 있습니다. 이 도구는 사진을 삭제하지 않습니다.
- **대용량 파일 및 오래된 파일**에는 크기 기준을 초과한 파일이 표시됩니다.
  10 MiB를 초과하고 설정한 기간보다 오래된 파일도 포함합니다.
  기본 기준은 100 MiB와 12개월입니다. 파일은 직접 선택해야 합니다.
- 항목별 화면에서 결과를 오른쪽 클릭하면 경로를 정리 대상에서 제외할 수 있습니다.
- Node.js 프로젝트의 `node_modules` 폴더를 정리할 수 있습니다. Rust 프로젝트의 `target` 폴더는 `cargo clean`으로 정리합니다.
- 휴지통 검사 범위는 현재 사용자의 `~/.Trash`입니다.
- **개발 도구 캐시**에서 각 도구의 캐시 경로를 확인하세요. Maven과 NuGet 캐시는 개별적으로 선택해야 합니다.
  [개발 도구별 정리 방법](DEV-TOOL-CACHES.md)을 참고하세요.

일반 권한으로 앱이나 잔여 파일, 중복 파일을 제거하면 해당 항목은 휴지통으로 이동합니다.
관리자 권한으로 영구 삭제할 때는 별도 확인이 필요합니다.
개요나 항목별 화면에서 캐시와 로그를 정리하면 파일이 영구 삭제될 수 있습니다.
휴지통 비우기, Docker 정리, 시뮬레이터 런타임 제거도 데이터를 영구 삭제할 수 있습니다.

### 폴더 사용량 비교

**저장 공간 탐색기**에서 폴더를 검사한 뒤 같은 폴더에서 **다시 검사**를 누르세요.
**이전 검사 대비**에는 폴더 전체의 사용량 변화가 표시됩니다.
**증감량** 열에서 각 항목의 사용량이 얼마나 늘거나 줄었는지 확인하세요.

- **변경 사항만 보기**를 켜면 새로 발견한 항목과 크기가 달라진 항목만 표시됩니다.
  이전 검사에 없던 경로에는 **새로 발견**이 표시됩니다.
- **목록에서 사라진 항목**을 누르면 이번 검사에서 찾지 못한 항목의 이름과 이전 크기를 볼 수 있습니다.
  항목이 다른 위치로 이동했거나 접근 권한이 바뀐 경우에도 이 목록에 표시될 수 있습니다.

PureMac은 비교 결과를 메모리에만 보관합니다.

### Apple 기능과 기기 백업

**Apple 기능**에서 Siri와 Apple Intelligence 설정 방법을 확인하세요.
버튼을 누르면 해당 설정 화면이나 앱이 열립니다. 변경은 열린 화면에서 직접 완료하세요.
macOS 버전에 따라 설정 이름과 경로가 다릅니다.

[Siri 설정 안내 화면 보기](../screenshots/l10n/ko-apple-features.png)

**Apple 기능 → 저장 공간**에서 모델 파일과 화면 보호기, 음악 제작 파일의 크기를 확인하세요.
표시된 용량 전체를 확보할 수 있는 것은 아닙니다.

iPhone과 iPad 백업은 자동으로 선택하거나 예약 정리하지 않습니다.
다른 복원용 백업이 있는지 먼저 확인하세요.
직접 선택한 백업만 확인 후 휴지통으로 옮깁니다.
[Apple 기능 및 저장 공간 안내](APPLE-FEATURES.md)에서 검사 조건을 확인할 수 있습니다.

### 설정과 시스템 도구

- **설정 → 예약**에서 검사 주기를 정하세요. 예약 검사는 PureMac이 실행 중일 때 작동합니다.
  자동 정리를 켜면 추가 확인 없이 파일을 영구 삭제할 수 있습니다.
  정리 대상의 전체 크기가 기본 기준인 100 MiB 이상일 때 실행합니다. 휴지통은 직접 비워야 합니다.
- **설정 → 메뉴 막대**에서 CPU와 메모리 사용량을 확인할 수 있습니다.
  모니터를 켜면 창을 닫아도 앱은 계속 실행됩니다.
- **성능**에서 프로세스와 로그인 항목을 확인하세요. Time Machine 로컬 스냅샷을 삭제하면 휴지통에서 복구할 수 없습니다.
- **보호**에서 FileVault와 방화벽 등 보안 설정을 확인하세요. 이 기능은 악성 코드를 검사하지 않습니다.
- **앱 업데이트**에서 Homebrew로 관리하는 앱을 선택해 업데이트하세요.
- **설정 → 업데이트**에서 PureMac의 새 버전을 확인하세요. 확인만으로 새 버전이 설치되지는 않습니다.

도구를 찾으려면 **⌘K**를 누르세요. 이전 화면으로 이동하려면 `⌘[`를 누르세요.

### 권한과 개인정보

현재 권한으로 검사를 시작할 수 있습니다.
보호된 위치가 검사에서 빠지면 **시스템 설정 → 개인정보 보호 및 보안 → 전체 디스크 접근 권한**을 확인하세요.
권한을 허용할 때는 검사에 사용할 앱의 경로를 확인하세요.

PureMac은 파일 검사와 정리를 Mac에서 처리합니다. 사용 통계나 검사한 파일 경로를 전송하지 않습니다.
GitHub 배포판 확인과 Homebrew 업데이트에는 인터넷 연결이 필요합니다.

### 명령줄 도구

명령줄 도구는 별도로 설치합니다. 앱의 언어 설정은 명령줄 도구에 적용되지 않습니다.
다음 명령은 도구를 설치한 뒤 삭제할 항목을 미리 보여 줍니다.

```bash
brew install momenbasel/tap/puremac-cli
puremac clean dev --dry-run
```

실제로 정리하면 파일이 영구 삭제됩니다. 실행 전에 [명령줄 사용 안내](../cli/README.md)를 읽으세요.

## 스크린샷

한국어를 추가한 PureMac v3.6.0의 테스트 화면입니다. 앱과 정리 항목에는 예시 데이터를 사용했습니다.
검사 범위와 저장 공간, 접근 권한은 Mac마다 다릅니다.

| 설정 안내 | 앱 제거 |
|---|---|
| ![첫 검사와 접근 권한을 설명하는 설정 안내](../screenshots/l10n/ko-onboarding.png) | ![앱과 관련 파일을 선택하는 화면](../screenshots/l10n/ko-app-uninstaller.png) |

| 불필요한 시스템 파일 | 불필요한 Xcode 파일 |
|---|---|
| ![시스템 캐시와 로그 목록](../screenshots/l10n/ko-system-junk.png) | ![Xcode 빌드 파일과 시뮬레이터 캐시 목록](../screenshots/l10n/ko-xcode-junk.png) |

| 사용자 캐시 |
|---|
| ![앱별 사용자 캐시 크기와 선택 항목](../screenshots/l10n/ko-user-cache.png) |

## 프로젝트 구조

```text
PureMac/
  Logic/Scanning/     - 앱과 관련 파일 검색
  Logic/Utilities/    - 로그 기록과 파일 크기 표시
  Models/             - 앱 정보, 검사 결과, 언어 설정
  Services/           - 파일 검사, 정리, 예약 작업
  ViewModels/         - 화면 상태와 작업 진행 관리
  Views/              - SwiftUI 화면
  ko.lproj/           - 한국어 문구와 권한 안내
```

## 기여

번역을 수정할 때는 [기여 안내](../CONTRIBUTING.md)를 참고하세요.
[문제 신고](https://github.com/momenbasel/PureMac/issues)에는 사용한 빌드와 macOS 버전, 표시 언어를 적어 주세요.
화면에 개인 파일 경로가 보이면 신고 전에 가리세요.

## 라이선스

PureMac은 [MIT 라이선스](../LICENSE)를 따릅니다.
