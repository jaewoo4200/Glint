# Glint RC 5 · 소스에서 빌드하기

앱만 설치하려면 [설치 안내](README.md#설치와-확인)에서 앱 ZIP을 받으세요. 직접 빌드할 때는 빌드 스크립트가 Git 커밋을 확인하므로 아래 명령으로 태그를 복제하세요.

## 빌드 환경

Apple Silicon Mac과 macOS 26 이상, Swift 6.2 이상을 포함한 정식 Xcode, XcodeGen, Python 3, Ruby, Git이 필요합니다. Xcode의 위치가 다르면 `DEVELOPER_DIR`를 지정하세요.

```sh
git clone --branch v0.1.0-rc.5 --single-branch https://github.com/jaewoo4200/Glint.git Glint-rc5
cd Glint-rc5
bash Glint/Tools/release.sh rc
```

결과는 `Glint/dist/Glint-0.1.0-14-arm64-rc-*/`에 생깁니다. RC 5는 개발자 계정 없이 임시 서명으로 빌드합니다. 이 명령은 설치된 앱을 교체하지 않습니다. 로컬에서 만든 ZIP은 빌드 환경이나 서명에 따라 게시한 ZIP과 체크섬이 다를 수 있습니다.

RC 5는 빌드 14입니다. 앱의 서명된 리소스에 MIT 라이선스와 Effi 출처 고지가 들어갑니다. [자동 검증](.github/workflows/rc-validation.yml)은 격리된 테스트와 ZIP 빌드를 실행한 뒤 서명과 체크섬을 검사합니다. 릴리스 게시는 별도로 진행합니다.

## 테스트 데이터로 확인하기

릴리스 태그는 배포 당시의 소스를 보존합니다. 테스트하려면 별도 폴더에 아래 명령으로 최신 `main`을 받으세요. 앱 제거 테스트의 모의 로그인 항목은 임시 폴더 안에서만 이동합니다. 대규모 파일 검사와 시간 제한 검사가 겹치지 않도록 테스트를 순서대로 실행합니다.

```sh
git clone --branch main --single-branch https://github.com/jaewoo4200/Glint.git Glint-tests
cd Glint-tests
```

별도 테스트 계정이나 임시 작업 폴더를 사용하세요. 아래 명령은 로컬 기기나 계정을 조회하는 네 가지 검사를 제외하고 규모 테스트를 포함합니다. 대규모 파일 생성은 임시 공간을 사용합니다.

```sh
(
  set -eu
  cd Glint/GlintKit
  work="$(mktemp -d)"
  mkdir "$work/home" "$work/tmp"
  export HOME="$work/home" CFFIXED_USER_HOME="$work/home" TMPDIR="$work/tmp/"
  export CLANG_MODULE_CACHE_PATH="$work/cache" SWIFTPM_MODULECACHE_OVERRIDE="$work/cache"
  export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
  GLINT_SCALE=1 GLINT_CLUTTER_BENCH=1 swift test -j 4 --no-parallel --scratch-path "$work/build" \
    --skip 'runDropsItemsThatAreNoLongerListed|runDropsSimulatorsThatAreNoLongerListed|liveSimctlListingsReturn|dryRunIsNotRefusedInATestProcess'
  printf 'Temporary test directory: %s\n' "$work"
)
```

[실기 테스트](Glint/Tools/LiveVerification/README.md)는 선택 사항입니다. `--beta-fixtures`도 실제 macOS 휴지통, 로그인 항목, 임시 프로세스를 사용하므로 별도 테스트 환경에서만 실행하세요.

## Building in English

Clone the release tag with Git using the commands above. Use an Apple silicon Mac with macOS 26 or newer, full Xcode with Swift 6.2 or later, XcodeGen, Ruby and Python 3. The packaging command writes an ad hoc signed, helper-free ZIP to `Glint/dist`. It does not install the app. The package includes Apple Events support for optional document automation. No Apple account is needed for this build.

For tests, clone the latest `main` as shown above. Its uninstaller tests move the sample launch agent inside the fixture directory. The test command runs suites serially, uses a temporary home, includes scale and mixed scan fixtures and skips four probes of local system state. Use a disposable test account for integration tests. See [distribution details](Glint/docs/distribution.md) and [credits](NOTICE.md).
