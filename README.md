<h1 align="center"><img src="screens/icon.png" alt="" width="42" align="absmiddle"> Glint</h1>

<p align="center">Mac에서 공간을 많이 차지하는 파일을 찾고, 어떤 사본을 남길지 직접 고르세요.</p>

<p align="center">
  <a href="https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-beta.4/Glint-0.1.0-beta.4-arm64.zip"><strong>Glint 0.1.0 Beta 4 다운로드 (ZIP · 8.4 MB)</strong></a><br>
  Apple Silicon · macOS 26 이상 · <a href="https://github.com/jaewoo4200/Glint/releases/tag/v0.1.0-beta.4">릴리스 노트</a> · <a href="#처음-써-보기">기능 둘러보기</a> · <a href="https://github.com/jaewoo4200/Glint/issues/new">피드백 보내기</a> · <a href="PRIVACY.md">개인정보 처리 안내</a> · <a href="README.en.md">English guide</a>
</p>

## 설치와 확인

> [!IMPORTANT]
> 이 베타는 임시 서명(ad hoc)을 사용하며 Developer ID 서명과 Apple 공증을 받지 않았습니다. **처음 실행할 때 Mac이 Glint를 차단할 수 있습니다.** 이 저장소에서 직접 다운로드했고 Glint를 신뢰할 때만 아래 안내를 따라 주세요.

터미널 없이 설치할 수 있습니다. 스크린샷은 macOS 26의 영어 화면이며, 설명에는 한국어와 영어 버튼 이름을 함께 적었습니다.

**Beta 1~3을 쓰고 계신가요?** 진행 중인 작업이 끝나면 Glint에서 <kbd>⌘</kbd> + <kbd>Q</kbd>로 앱을 종료하세요. 새 ZIP을 풀고 응용 프로그램 폴더에 옮길 때 **대치(Replace)**를 선택하세요. 기존 정리 기록을 유지하려면 설정에서 Glint 제거를 실행하지 마세요. 새 버전에서 실행 허용이나 권한을 다시 요청할 수 있습니다.

### 1. 내 Mac을 확인하고 ZIP 받기

화면 왼쪽 위 **Apple 메뉴() → 이 Mac에 관하여**를 여세요. ‘칩’에 Apple M2 같은 Apple 칩 이름이 표시되고 macOS 버전이 26 이상이면 [Glint 설치 파일 받기](https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-beta.4/Glint-0.1.0-beta.4-arm64.zip)를 클릭하세요. Intel Mac은 이 베타를 실행할 수 없습니다.

<details>
<summary>선택 사항 · 받은 ZIP이 게시된 파일과 일치하는지 확인하기</summary>

ZIP을 열기 전에 [SHA256SUMS.txt](https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-beta.4/SHA256SUMS.txt)를 ZIP과 같은 폴더에 받으세요. 파일 이름을 바꾸지 않은 상태에서 해당 폴더의 터미널을 열고 아래 명령을 실행하세요.

```sh
shasum -a 256 -c SHA256SUMS.txt
```

ZIP 이름 옆에 `OK`가 표시되면 게시된 파일과 일치합니다. 일치하지 않으면 설치를 중단하세요. 이 검사는 Apple의 개발자 인증이나 공증을 대신하지 않습니다.

</details>

### 2. 압축을 풀고 응용 프로그램으로 옮기기

1. 화면 아래나 옆에 있는 Dock에서 파란색 웃는 얼굴 **Finder**를 클릭하고 왼쪽 <strong>다운로드(Downloads)</strong>를 여세요.
2. `Glint-0.1.0-beta.4-arm64.zip`을 두 번 클릭하세요. 이미 **Glint** 아이콘이 보이면 압축이 풀린 상태입니다.
3. 아래 화면처럼 **Glint.app**을 선택한 뒤 마우스로 끌어 왼쪽 **응용 프로그램(Applications)** 폴더에 놓으세요. Mac 설정에 따라 이름이 **Glint**로만 보일 수 있습니다.

아래 예시는 Beta 1 화면입니다. 이번에 받은 ZIP 이름에는 `beta.4`가 들어갑니다.

<img src="screens/install/finder.png" width="920" alt="Finder 왼쪽의 Applications와 Downloads, 오른쪽의 ZIP과 그 아래 파란색으로 선택한 Glint.app">

<strong>응용 프로그램이 안 보이나요?</strong> Glint 아이콘을 한 번 클릭하고 <kbd>⌘</kbd> + <kbd>C</kbd>로 복사하세요. Finder 상단 메뉴 **이동 → 응용 프로그램**을 연 뒤 <kbd>⌘</kbd> + <kbd>V</kbd>로 붙여 넣으세요.

### 3. Glint를 열고 첫 경고 확인하기

**응용 프로그램** 폴더에서 **Glint**를 두 번 클릭하세요. 앱 창이 열리면 설치가 끝났습니다. [처음 써 보기](#처음-써-보기)로 이동하세요.

아래처럼 Apple이 Glint에 악성 소프트웨어가 없는지 **확인할 수 없다**고 하면, 맨 아래 <strong>완료(Done)</strong>를 누르세요. 위쪽의 파란 버튼 <strong>휴지통으로 이동(Move to Trash)</strong>을 누르면 Glint가 휴지통으로 옮겨집니다.

<img src="screens/install/warning.png" width="260" alt="Glint.app을 열 수 없다는 경고창. 파란색 Move to Trash 버튼 바로 아래에 Done 버튼이 있습니다.">

> [!WARNING]
> Mac이 **앱이 손상됐다**, **컴퓨터를 손상시킨다** 또는 **악성 소프트웨어를 감지했다**고 경고하면 여기서 멈추세요. 아래 실행 허용 절차를 사용하지 마세요. [Apple의 경고 유형별 안내](https://support.apple.com/ko-kr/102445)를 확인하세요.

### 4. 시스템 설정에서 Glint 찾기

화면 왼쪽 위 <strong>Apple 메뉴() → 시스템 설정(System Settings)</strong>을 여세요. 왼쪽 목록에서 손바닥 아이콘이 있는 <strong>개인정보 보호 및 보안(Privacy & Security)</strong>을 클릭하세요.

<img src="screens/install/privacy.png" width="216" alt="시스템 설정 왼쪽의 손바닥 아이콘과 Privacy &amp; Security 메뉴">

오른쪽 화면을 아래로 내려 <strong>보안(Security)</strong>을 찾으세요. 아래처럼 차단된 앱 이름이 **Glint.app**인지 확인하세요.

<img src="screens/install/open-anyway.png" width="485" alt="Mac이 Glint.app을 차단했다는 문구와 같은 줄 오른쪽에 있는 Open Anyway 버튼">

### 5. Glint만 허용하고 실행하기

1. Glint를 신뢰하는 경우에만 위 화면처럼 **Glint.app** 오른쪽의 <strong>그래도 열기(Open Anyway)</strong>를 클릭하세요. 다른 보안 설정은 바꿀 필요가 없습니다.
2. 다시 경고가 뜨면 앱 이름을 확인하고 **열기(Open)** 또는 <strong>그래도 열기(Open Anyway)</strong>를 선택하세요. Mac이 인증을 요청하면 Mac 로그인 암호를 입력하거나 Touch ID로 확인하세요.
3. Glint 창이 나타나면 설치가 끝났습니다. 다음부터는 **응용 프로그램 → Glint**를 두 번 클릭해 여세요.

**‘그래도 열기’가 안 보이나요?** 먼저 응용 프로그램에서 Glint를 한 번 열어 차단 경고를 확인해야 합니다. 버튼은 실행 시도 후 [약 1시간 동안](https://support.apple.com/ko-kr/guide/mac-help/mh40616/mac) 표시됩니다. 시간이 지났다면 3단계부터 다시 시도하세요. 회사나 학교가 관리하는 Mac에서는 실행이 제한될 수 있습니다.

## 처음 써 보기

처음에는 별도 테스트 계정에서 복사본으로 시험해 보세요. 중요한 파일을 정리하기 전에 휴지통 이동과 복원을 먼저 확인하세요.

![공간 지도에서 다운로드 폴더를 살펴보고 두 파일을 선택한 모습](screens/space-map.png)

1. **공간 지도**에서 폴더를 열어 보세요. 원이 클수록 공간을 많이 차지합니다. 오른쪽 목록에서 크기순으로 확인하고, 낯선 파일은 Finder에서 열어 보세요.
2. **잡동사니 → 중복**에서 같은 내용의 파일을 비교하세요. 보관할 사본에는 자물쇠가 표시됩니다. **유사 이미지**는 서로 다른 사진일 수 있으니 한 장씩 확인하세요.
3. 선택한 경로와 용량을 확인하고 **휴지통으로 옮기기**를 누르세요. 휴지통에 그대로 남은 복원 가능 항목은 정리 기록에서 되돌릴 수 있습니다. 영구 삭제하거나 휴지통을 비운 항목은 Glint에서 복원할 수 없습니다.

| 남길 사본과 정리할 사본 구분 | 휴지통으로 옮긴 항목 확인 |
| --- | --- |
| ![중복 파일 중 한 사본을 남기고 다른 사본을 선택한 모습](screens/duplicates.png) | ![두 파일이 휴지통으로 이동한 결과와 정리 기록 버튼](screens/moved.png) |

화면에 보이는 파일과 용량은 예시 데이터입니다. 휴지통으로 옮긴 파일은 비우기 전까지 저장 공간을 차지합니다.

## Beta 4에서 바뀐 점

- **공간 지도 → 용량 변화**에서 ‘이 스캔을 기준으로’를 누르세요. 나중에 같은 폴더나 디스크를 같은 권한으로 스캔하면 Xcode, Docker, Node.js, Python, AI 모델 등 종류별 증감을 볼 수 있습니다. 분류는 폴더 이름으로 추정합니다. 폴더별 비교는 두 번 모두 상위 64개에 든 바로 아래 폴더를 대상으로 합니다. 새 폴더와 사라진 폴더의 크기도 전체 합계에는 반영됩니다.
- **설정 → 일반 → 정리 방식**에서 정크 파일을 처리하는 방식을 고르세요. 처음 설치하면 휴지통 이동만 허용하는 ‘안전’으로 시작합니다. 이전에 캐시를 즉시 지우도록 명시한 경우 ‘표준’으로 이어집니다. 표준은 일부 캐시를 영구 삭제하고 ‘고급’은 도구 실행과 휴지통 비우기도 허용합니다. 다른 모듈의 작업은 별도로 확인하세요.
- **휴지통 보호**가 강화됐습니다. Glint가 최근 30일 내 옮긴 항목은 비울 수 없습니다. 필요한 월별 기록이 없거나 손상되면 휴지통 추천과 비우기를 모두 막습니다. 새 설치 또는 월초에도 이 제한이 적용될 수 있습니다.
- **점검·정리 → 여유 공간 변화와 처리 내역**에서 정리 전후 실제 여유 공간, 처리 계획, 삭제량, 휴지통 이동량과 제외 건수를 확인하세요. 다른 앱과 APFS의 영향으로 수치는 다를 수 있습니다.
- **기록**에서 이름이나 경로를 검색하고 검색 결과의 복원 가능 항목을 한 번에 되돌릴 수 있습니다. 접힌 항목도 포함되니 확인 창의 개수를 살펴보세요. 로그 보관 기간도 선택할 수 있습니다.
- **설정 → 일반**에서 베타 버전 포함 여부를 선택하고 새 버전의 변경 사항을 미리 볼 수 있습니다. 자동 확인은 기본적으로 꺼져 있습니다. 버전을 바꾸려면 [릴리스 목록](https://github.com/jaewoo4200/Glint/releases)에서 원하는 ZIP을 받아 위의 설치 순서를 따르세요. 이전 버전에선 새 설정이 보이지 않을 수 있습니다. 언어를 바꾼 뒤에는 앱을 완전히 종료했다가 다시 여세요.

## 기록과 복원

- **되돌림 상태가 유지됩니다.** 기록에서 복원한 항목은 앱을 다시 열어도 ‘되돌림’으로 표시됩니다. 휴지통에서 사라지거나 다른 파일로 바뀐 항목은 다시 확인합니다.
- **정리 기록을 저장하지 못하면 알려 줍니다.** 작업 도중 경고가 나타나면 같은 작업을 반복하기 전에 Finder와 휴지통에서 실제 파일 위치를 확인하세요.
- **설정에서 오류를 제보할 수 있습니다.** 버전과 동작 상태를 검토한 뒤 필요한 부분만 복사할 수 있고, 파일명이나 로그를 자동으로 첨부하지 않습니다. [개인정보 처리 안내](PRIVACY.md)에서 기록이 저장되는 위치와 AI 도우미의 전송 범위를 확인하세요.

## 베타에서 알아둘 점

- 관리자 도우미와 관리자 소유 앱 제거, iCloud 휴지통 비우기, 로컬 스냅샷 삭제, 강제 공간 확보, Glint 자체 제거는 이번 배포에서 제외했습니다.
- 기본 스캔에는 AI 키가 필요 없습니다. AI 도우미를 사용하고 전송을 승인하면 검토한 질문과 요약이 선택한 제공업체로 전송됩니다.
- 업데이트는 [릴리스 목록](https://github.com/jaewoo4200/Glint/releases)에서 새 ZIP을 받아 앱을 교체하는 방식입니다. 앱 서명이 바뀌면 macOS가 권한을 다시 요청할 수 있습니다.

## 피드백

[새 이슈](https://github.com/jaewoo4200/Glint/issues/new)에 macOS 버전, Glint 버전, 재현 순서, 기대한 결과와 실제 결과를 알려 주세요. **이슈는 공개됩니다.** 개인 파일명, 경로, 계정 정보, API 키가 보이는 화면이나 로그는 올리지 마세요.

이 저장소는 Glint 배포와 피드백 접수용입니다. 앱 소스코드는 비공개입니다. GitHub에서 자동으로 제공하는 `Source code` 압축 파일에는 한국어와 영어 안내문, 개인정보 처리 안내, 예시 이미지만 들어 있습니다.
