# Glint 개인정보 처리 안내

[English privacy notice](#english-privacy-notice)

적용 대상은 macOS용 Glint 0.1.0 RC 5입니다. 스캔과 정리는 Mac에서 실행됩니다. 기본 기능에는 회원 가입이나 AI 키가 필요하지 않습니다.

## Mac에서 확인하는 정보

- 선택한 기능과 허용한 권한에 따라 파일 이름, 경로, 크기, 수정 시각, 설치한 앱과 로그인 항목, 실행 중인 프로세스 정보를 확인합니다. 중복 파일 비교나 유사 사진 찾기에는 파일 내용이나 이미지도 사용합니다.
- 미완료 다운로드를 확인할 때 지원하는 브라우저의 다운로드 기록을 읽을 수 있습니다. 메뉴 막대의 기기 정보를 사용할 때는 연결된 기기 이름과 배터리 상태를 확인할 수 있습니다.
- 전체 디스크 접근 권한을 허용하지 않아도 접근 가능한 범위에서 사용할 수 있습니다. **시스템 설정 → 개인정보 보호 및 보안**에서 승인한 권한을 바꿀 수 있습니다.

- 메뉴 막대의 전송률은 네트워크 인터페이스의 누적 송수신량 차이로 계산합니다. 전송 내용을 읽지 않습니다. 사용량 추이는 메모리에 유지합니다.
- 잡동사니 재검사에 쓰는 파일 식별 정보, 크기, 시각과 해시를 이 Mac의 `clutter-digests-v1.json`에 최대 32,768개 저장합니다. 캐시에 이름, 경로나 파일 내용 자체는 넣지 않습니다. 저장한 지 7일이 지난 캐시는 다시 열 때 무시합니다. 이 기간은 디스크에서 자동 삭제되는 기한을 의미하지 않습니다. 검사 범위별 파일 수와 탐색 시간도 로컬 설정에 저장합니다.
- 화면 공유 모드는 직접 켜야 합니다. 파일 목록이나 기록을 화면에서 가려도 로컬 기록은 유지됩니다. 다른 앱, 시스템 알림이나 공유 전에 이미 노출된 내용은 가리지 않습니다.

## 저장되는 기록과 삭제

설정, 제외 목록, 앱 목록 캐시, 최근 스캔 요약과 정리 기록은 Mac에 저장됩니다. 복원에 쓰이는 기록에는 원래 경로, 휴지통 경로, 파일 식별 정보, 처리 시각과 결과가 포함될 수 있습니다.

- 기록 화면에는 최근 30일이 표시됩니다. 월별 로그는 기본적으로 기한 없이 보관합니다. 30일, 90일 또는 365일을 선택하면 기록 화면을 열 때 해당 기한이 완전히 지난 월별 로그만 영구 삭제합니다. 읽을 수 없거나 작업이 중단된 로그는 남을 수 있습니다. 앱을 Finder로 옮겨도 설정과 키가 남을 수 있습니다.
- 공간 지도에서 직접 기준을 저장하면 한 개의 비교 기준이 이 Mac에 남습니다. 날짜, 용량, 분류, 누락 건수와 해시로 변환한 비교 식별자를 저장합니다. 원래 이름과 경로는 기준에 저장하지 않습니다. 공간 지도 → 용량 변화 → 기준 지우기에서 삭제할 수 있습니다.
- Glint는 스캔 결과나 오류 로그를 개발자에게 자동으로 보내지 않습니다.

## 자동화를 사용하는 경우

자동 분류, 문서 자동 저장, 유휴 문서 닫기와 앱 종료는 기본적으로 꺼져 있습니다. 기존 연결도 앱별로 문서 제어를 허용할 때까지 읽기 전용입니다. 기능에 따라 선택한 폴더의 파일 정보, 앱의 활동 시각, 연결한 편집기의 문서 경로와 변경 여부를 확인합니다. 편집기를 제어하려면 macOS에서 자동화 권한을 요청할 수 있습니다. 규칙을 켜면 앱이 실행 중일 때 파일을 옮기거나 원본 문서에 저장할 수 있습니다. 편집기의 저장 동작은 Glint에서 취소할 수 없습니다.

점검·정리 전후의 시동 디스크 여유 공간 차이는 월간·누적 합계로 저장합니다. 이 합계에는 파일명이나 경로가 포함되지 않습니다. 자동화로 휴지통에 보낸 항목도 정리 기록에 남습니다.

파일 분류 도중 앱이 종료되면 복구할 수 있도록 이동 전에 원래 경로와 파일 식별 정보 등을 로컬 복원 기록에 씁니다. 자동화 설정, 최근 활동 120건과 최근 20회분의 파일 분류 경로 및 복원 정보는 Mac에 보관합니다. 활동 기록을 지워도 분류 취소 정보는 남아 있습니다. 손상된 복원 기록을 보관하고 새로 시작하면 원래 경로가 포함될 수 있는 별도 복사본이 로컬에 남습니다. [지원 앱과 동작 조건](Glint/docs/automation.md)을 확인하세요.

## 업데이트를 확인하는 경우

자동 확인은 기본적으로 꺼져 있습니다. 설정에서 **지금 업데이트 확인**을 누르거나 **하루 한 번 새 버전 확인**을 켜면 Glint가 GitHub의 공개 릴리스 목록을 요청합니다. 자동 확인은 앱을 열거나 다시 활성화할 때 하루에 한 번까지 시도합니다. GitHub는 접속 IP 등 일반적인 웹 요청 정보를 받습니다. Glint는 파일 목록, 계정, API 키, 정리 기록을 이 요청에 첨부하지 않습니다.

설정과 마지막 확인 시각, 확인한 버전 및 닫은 알림은 Mac에 저장됩니다. 새 버전 링크를 누르면 브라우저에서 GitHub가 열립니다. Glint가 설치 파일을 자동으로 내려받거나 앱을 교체하지 않습니다.

## 외부 AI 안내를 사용하는 경우

사용자가 질문과 요약을 검토하고 전송하면 선택한 업체(OpenAI 또는 Anthropic)에 질문, 범주별 항목 수와 용량, 모델 ID, 응답을 위한 지시문이 전달됩니다. 사용자 API 키는 인증에 쓰이며 저장을 선택하면 Mac 키체인에 저장됩니다. 키 관리에서 삭제할 수 있습니다.

파일명, 경로와 파일 내용을 요약에 자동으로 넣지 않습니다. 민감한 정보 경고는 모든 내용을 감지하지 못하며 질문을 자동으로 수정하지 않습니다. 직접 입력한 질문은 그대로 전송되므로 민감한 정보는 지우고 보내세요. 외부 요청에는 해당 업체의 데이터 처리 조건과 API 요금이 적용됩니다.

## 문의와 오류 제보

설정의 제보용 정보에는 앱과 macOS 버전, 빌드, 기기 아키텍처, 정리 방식, 디스크 접근·기록·업데이트 상태가 표시됩니다. GitHub 링크를 열면 브라우저에서 GitHub에 접속합니다. 버전 정보나 로그를 자동 첨부하지 않습니다.

[GitHub 이슈](https://github.com/jaewoo4200/Glint/issues/new)는 공개됩니다. 문제 상황을 테스트 파일로 재현하고, 직접 쓰는 글이나 화면에서 개인 파일명, 계정, 경로, 키를 가려 주세요. 제보를 제출하면 내용과 첨부 파일은 GitHub에서 공개적으로 처리됩니다.

## English privacy notice

Glint 0.1.0 RC 5 scans and cleans on your Mac. Basic features require no account or AI key.

- **Local access.** Depending on the features and permissions you choose, Glint reads file names, paths, sizes, dates, installed apps, processes and login items. Duplicate and photo comparison reads file or image content. Download analysis can check supported browsers’ download records. The optional menu bar can read connected device names and battery status. Full Disk Access is optional. Review permissions in System Settings → Privacy & Security.
- **Local records.** Settings, exclusions, app caches, recent scan summaries and cleanup records stay on your Mac. Restore records may include original and Trash paths, file identifiers, times and outcomes. History shows 30 days. Monthly logs are kept indefinitely by default. With a 30, 90 or 365 day retention period, opening History permanently removes whole expired months. Damaged or interrupted logs may remain. Keep logs private. Moving only the app to Trash can leave preferences and keys behind.
- **Status and reports.** Network rates use interface byte counters without reading traffic contents. Trend samples stay in memory. Glint stores up to 32,768 file metadata and digest entries locally in `clutter-digests-v1.json`. This cache excludes names, paths and file contents. Snapshots older than seven days are ignored on load. Expiration does not erase the file. Local preferences include file counts and scan durations. Monthly and cumulative free-space changes are stored locally without file names or paths.
- **Recovery.** Automated moves to Trash appear in cleanup history. Before organizing a file, Glint saves local recovery information including the original path and file identity in case the operation is interrupted.
- **Space Map.** Saving a baseline stores one local snapshot with dates, sizes, categories, issue counts and hashed identifiers. Original paths and names are excluded from this snapshot. Delete it in Space Map → Growth → Clear baseline.
- **Automation.** Automatic filing, saving, closing idle documents and quitting apps are off by default. Glint may inspect file metadata in selected folders, app activity times, document paths and edit status in connected editors. macOS may request Automation permission. Enabled rules can move files and save original documents while Glint runs. Glint cannot undo saves. Automation settings, up to 120 recent events and paths and recovery information for the last 20 filing batches stay on this Mac. Existing connections start read-only until you opt in to control each editor. Clearing activity leaves filing undo information intact. Archiving a damaged recovery record keeps a local copy that may include paths.
- **Updates.** Automatic checks default to off. Manual checks and optional daily checks on launch or return request the public release list from GitHub. GitHub receives standard connection information such as your IP address. No file lists, account details, API keys or cleanup records are attached. Check times, versions and dismissed notices stay on your Mac. Links open GitHub in a browser. Download and installation are manual.
- **Optional AI.** After review and confirmation, your chosen provider (OpenAI or Anthropic) receives your question, per-category counts and sizes, model ID and instructions. Glint does not automatically attach file names, paths or contents. Remove sensitive information from questions. Your API key authenticates the request. Saved keys are kept in Keychain and can be deleted in key settings. Provider terms and charges apply.
- **Screen sharing.** Manually enable sharing mode before presenting. It hides sensitive Glint views and keeps local records intact. Other apps and system alerts remain visible. AI warnings cannot detect every secret and do not edit your question.
- **Support.** Glint does not automatically send scans or error logs to the developer. The support summary shows the Glint version, build, macOS version, architecture, cleanup preset, disk access, history and update status. No logs or version information are attached to the GitHub link. [Issues](https://github.com/jaewoo4200/Glint/issues/new) are public. Use test files and redact sensitive details in descriptions and screenshots.
