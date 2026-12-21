<p align="center"><img src="screens/icon.png" alt="" width="92"></p>

<h1 align="center">Glint</h1>

<p align="center">Mac에서 공간을 많이 차지하는 파일을 찾고, 어떤 사본을 남길지 직접 고르세요.</p>

<p align="center">
  <strong>0.1.0 Beta 1 · Apple Silicon · macOS 26 이상</strong><br>
  <a href="https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-beta.1/Glint-0.1.0-beta.1-arm64.zip"><strong>베타 ZIP 다운로드</strong></a> ·
  <a href="https://github.com/jaewoo4200/Glint/releases/tag/v0.1.0-beta.1">릴리스 노트</a> ·
  <a href="https://github.com/jaewoo4200/Glint/issues/new">피드백 보내기</a>
</p>

> [!IMPORTANT]
> 이 베타는 임시 서명(ad hoc)으로 배포합니다. Developer ID 서명과 Apple 공증을 받지 않아 macOS가 실행을 차단할 수 있습니다. 처음에는 별도 테스트 계정에서 사본으로 사용해 보세요.

![공간 지도에서 다운로드 폴더를 살펴보고 두 파일을 선택한 모습](screens/space-map.png)

## 처음 써 보기

1. **공간 지도**에서 폴더를 열어 보세요. 원이 클수록 공간을 많이 차지합니다. 오른쪽 목록에서 크기순으로 확인하고, 낯선 파일은 Finder에서 열어 보세요.
2. **잡동사니 → 중복**에서 같은 내용의 파일을 비교하세요. 보관할 사본에는 자물쇠가 표시됩니다. **유사 이미지**는 서로 다른 사진일 수 있으니 한 장씩 확인하세요.
3. 선택한 경로와 용량을 확인하고 **휴지통으로 옮기기**를 누르세요. 휴지통에 그대로 남은 복원 가능 항목은 정리 기록에서 되돌릴 수 있습니다. 영구 삭제하거나 휴지통을 비운 항목은 Glint에서 복원할 수 없습니다.

| 남길 사본과 정리할 사본 구분 | 휴지통으로 옮긴 항목 확인 |
| --- | --- |
| ![중복 파일 중 한 사본을 남기고 다른 사본을 선택한 모습](screens/duplicates.png) | ![두 파일이 휴지통으로 이동한 결과와 정리 기록 버튼](screens/moved.png) |

화면에 보이는 파일과 용량은 예시 데이터입니다. 휴지통으로 옮긴 파일은 비우기 전까지 저장 공간을 차지합니다.

## 설치와 확인

1. [앱 ZIP](https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-beta.1/Glint-0.1.0-beta.1-arm64.zip)과 [SHA256SUMS.txt](https://github.com/jaewoo4200/Glint/releases/download/v0.1.0-beta.1/SHA256SUMS.txt)를 같은 폴더에 받으세요. Intel Mac은 지원하지 않습니다.
2. 해당 폴더에서 터미널을 열고 `shasum -a 256 -c SHA256SUMS.txt`를 실행하세요. 파일 이름 옆에 `OK`가 표시되면 게시한 ZIP과 일치합니다. 이 검사는 Apple의 개발자 인증이나 공증을 대신하지 않습니다.
3. ZIP을 풀고 `Glint.app`을 응용 프로그램으로 옮겨 실행하세요. 실행이 차단되면 [Apple의 앱 안전 안내](https://support.apple.com/ko-kr/102445)를 먼저 읽어 주세요. 출처와 파일을 신뢰하고 macOS가 해당 옵션을 제공할 때만 **시스템 설정 → 개인정보 보호 및 보안 → 그래도 열기**를 사용하세요. 조직이 관리하는 Mac에서는 실행이 제한될 수 있습니다.

## 베타에서 알아둘 점

- 관리자 도우미는 포함하지 않았습니다. 도우미가 필요한 시스템 캐시 정리 등은 사용할 수 없으며, 일부 작업 시 Finder가 승인을 요청할 수 있습니다.
- 기본 스캔에는 AI 키가 필요 없습니다. AI 도우미를 사용하고 전송을 승인하면 검토한 질문과 요약이 선택한 제공업체로 전송됩니다.
- 업데이트는 [릴리스 목록](https://github.com/jaewoo4200/Glint/releases)에서 새 ZIP을 받아 앱을 교체하는 방식입니다. 앱 서명이 바뀌면 macOS가 권한을 다시 요청할 수 있습니다.

## 피드백

[새 이슈](https://github.com/jaewoo4200/Glint/issues/new)에 macOS 버전, Glint 버전, 재현 순서, 기대한 결과와 실제 결과를 알려 주세요. **이슈는 공개됩니다.** 개인 파일명, 경로, 계정 정보, API 키가 보이는 화면이나 로그는 올리지 마세요.

이 저장소는 Glint 배포와 피드백 접수용입니다. 앱 소스코드는 비공개입니다. GitHub에서 자동으로 제공하는 `Source code` 압축 파일에는 이 안내문과 이미지만 들어 있습니다.
