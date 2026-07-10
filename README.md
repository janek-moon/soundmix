# SoundMix

macOS 메뉴바에서 **앱별(소스별) 음량**을 조절하는 앱. SoundSource의 핵심 기능(앱별 볼륨/음소거)을 Apple 공식 API인 **Core Audio process tap**(macOS 14.2+)으로 구현했다 — 가상 드라이버·커널확장·재부팅 없음.

## 빌드 및 설치

```bash
./build.sh                          # 유니버설 빌드 + 번들 조립 + ad-hoc 서명 + 검증
open build/SoundMix.app

./scripts/package-release.sh 0.1.0  # dist/에 ZIP + SHA-256 + Homebrew Cask 생성
```

`build/SoundMix.app`은 arm64와 x86_64를 모두 포함한다. 로컬 Homebrew tap에서는 생성된 `dist/Casks/soundmix.rb`를 설치할 수 있다:

```bash
brew tap-new <owner>/soundmix-local
cp dist/Casks/soundmix.rb "$(brew --repository <owner>/soundmix-local)/Casks/"
brew install --cask <owner>/soundmix-local/soundmix
```

원격 `brew install --cask <owner>/tap/soundmix` 배포는 GitHub Release와 인증된 tap 저장소를 만든 뒤 활성화한다. 테스트는 `swift test`(유닛) + `bash Tests/Packaging/package_release_test.sh`(패키징).

- 요구사항: macOS 14.4+, Xcode(또는 Command Line Tools) — Swift 6 툴체인.
- 메뉴바 전용 앱(LSUIElement)이라 Dock에는 나타나지 않는다. 종료는 패널 하단 **Quit** 버튼.

## 사용법

1. 메뉴바의 슬라이더 아이콘(⎚)을 클릭하면 **오디오 클라이언트를 연 앱 목록**이 뜬다.
   - 앱 이름 옆 초록 스피커(🔊)는 지금 실제로 소리를 내고 있다는 표시다.
   - 목록은 0.5초 주기로 갱신된다 — 앱이 재생을 시작하면 곧 나타난다.
2. **슬라이더**(0–100%)로 앱별 음량을 조절하고, 오른쪽 스피커 버튼으로 **음소거**한다.
3. **첫 슬라이더 조작 시** "시스템 오디오 녹음" 권한 프롬프트가 뜬다. 허용해야 동작한다.
   - 거부하면 패널 상단에 권한 안내 배너가 표시된다. 시스템 설정 > 개인정보 보호 및 보안에서 허용 후 다시 조작하면 된다.
   - 탭이 활성화된 동안 메뉴바에 보라색 캡처 인디케이터가 뜨는 것은 정상이다(모든 process tap 앱 공통, SoundSource도 동일).
4. **System Sounds** 행은 시스템 사운드 데몬(systemsoundserverd)을 제어한다. 아래 "무엇이 잡히고 안 잡히나" 참조.
5. SoundMix를 종료하면 모든 탭이 해제되고 앱들의 원래 음량으로 복귀한다. SoundMix가 비정상 종료해도 탭은 fail-open이라 원본 오디오가 자동 복구된다.
6. 앱별 볼륨·음소거 설정은 번들 ID 기준으로 저장되어 **대상 앱이나 SoundMix를 재시작해도 유지**되며, 앱이 다시 나타나면 자동으로 재적용된다.
7. 세션 생성/재구성이 실패하면 해당 앱은 원래 오디오 경로로 복구되고, 패널 상단에 닫을 수 있는 오류 배너가 표시된다.

## 무엇이 잡히고 안 잡히나 (실측 확인)

| 소리 | 잡히는 곳 | 비고 |
|---|---|---|
| 일반 앱 자체 재생 (브라우저, 음악 앱 등) | 해당 앱 행 | 헬퍼 프로세스(예: Chrome Helper)는 본체로 묶임 |
| **알림 배너 사운드** (cmux 등 모든 앱의 알림) | **System Sounds 행** | 알림음은 보낸 앱이 아니라 systemsoundserverd가 재생함 — 앱별 분리 불가. 특정 앱 알림음만 끄려면 시스템 설정 > 알림 > 해당 앱 > "알림 사운드 재생" 끄기 |
| 시스템 경고음, 인터페이스 효과음 | System Sounds 행 | 알림음과 한 묶음 |
| **CLI 재생** (afplay, peon-ping 등) | **안 잡힘** | 번들 ID 없는 단명 프로세스라 목록에 뜨지 않음. peon-ping은 `peon volume 0.3`처럼 자체 볼륨 설정 사용 |
| 메뉴바 전용(액세서리) 앱의 자체 재생 | 안 잡힘 | 현재 목록 필터가 일반(Foreground) 앱만 표시 |
| **같은 앱의 다중 인스턴스** (예: Chrome 2개) | 한 묶음 (행 1개) | 번들 ID 단위 그룹핑 — 하나의 행으로 표시되며 함께 조절됨 |
| 브라우저 탭별 조절 | 불가 | 브라우저가 내부에서 이미 믹싱 후 출력 — Core Audio로 분리 불가(확장 프로그램 영역) |

## 동작 원리

1. `kAudioHardwarePropertyProcessObjectList`로 오디오 클라이언트를 연 앱을 열거해 메뉴바 패널에 나열한다.
2. 슬라이더를 100%에서 처음 움직이면 그 앱의 프로세스들에 `CATapDescription(muteBehavior: .mutedWhenTapped)` 탭을 생성한다 — 앱의 원본 출력은 음소거되고 샘플이 우리 쪽으로 들어온다.
3. 탭 전용 private aggregate device의 IOProc이 샘플을 락프리 링버퍼에 쓰고, 별도 HAL Output AudioUnit이 링버퍼를 읽어 **게인을 곱한 뒤** 현재 기본 출력장치로 재생한다. 슬라이더 = 게인.
4. 한 번도 조절하지 않은 앱은 아예 탭하지 않아 네이티브 오디오 경로를 그대로 유지한다. 단, 한 번이라도 조절한 앱은 슬라이더를 100%로 되돌려도 앱이 종료될 때까지 탭이 유지된다(게인 1.0 투명 통과) — 전환 시 소리 끊김을 첫 조작 1회로 제한하기 위한 설계다.

출력장치를 aggregate에 중첩하지 않고 독립 AUHAL로 재생하는 구조(링버퍼 + Catmull-Rom 드리프트 보정)는 [Fabar](https://github.com/gigaptera/fabar)(MIT)의 검증된 설계를 가져온 것이다. USB/Thunderbolt/멀티아웃 장치를 재구성하지 않아 왜곡이 없다.

## 개인정보 보호

SoundMix는 시스템 오디오 녹음 권한을 사용하지만 오디오를 파일로 저장하거나 분석·전송하지 않는다. 캡처된 PCM은 메모리의 제한된 링버퍼를 거쳐 현재 출력 장치로 즉시 재생된다. 런타임에 네트워크 접근도 없다.

## MVP 제한

- macOS 14.4 이상이 필요하다.
- 최초 조절 시 시스템 오디오 녹음 권한이 필요하다.
- ad-hoc 서명 빌드는 Gatekeeper 경고 또는 **재빌드 후 TCC 재승인**을 요구할 수 있다 (서명 identity가 매번 바뀜).
- 출력 장치 변경과 절전 복귀 시 활성 세션을 재구성하므로 짧은 끊김이 발생할 수 있다 (FineTune처럼 듀얼탭 크로스페이드로 개선 가능).
- 브라우저의 렌더러·헬퍼는 하나의 앱 행으로 묶인다 (탭별 볼륨 없음).
- 같은 앱 다중 인스턴스의 개별 조절은 미지원 — PID 부모 체인 기반 인스턴스 그룹핑으로 확장 가능.
- afplay 등 익명 프로세스를 묶는 "Other" 행 미구현 — 글로벌 탭(`initStereoGlobalTapButExcludeProcesses`)으로 추가 가능.
- 100% 초과 증폭, EQ, 앱별 출력 장치 선택은 제공하지 않는다.
- **Background Music과 동시 사용 주의**: 가상 장치가 기본 출력을 점유하면 SoundMix의 재생 경로와 겹칠 수 있다.

## 크레딧

- 오디오 코어(`Sources/SoundMix/Audio/`)와 앱 모니터는 [Fabar](https://github.com/gigaptera/fabar) (MIT License, Copyright (c) 2024-2026 Gigaptera)에서 어댑테이션.
- process tap 패턴의 원전: [AudioCap](https://github.com/insidegui/AudioCap) (BSD-2), Apple "[Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)".
- 상세 고지는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 참조.
