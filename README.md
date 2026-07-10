# SoundMix

macOS 메뉴바에서 **앱별(소스별) 음량**을 조절하는 프로토타입. SoundSource의 핵심 기능(앱별 볼륨/음소거)을 Apple 공식 API인 **Core Audio process tap**(macOS 14.2+)으로 구현했다 — 가상 드라이버·커널확장·재부팅 없음.

## 빌드 & 실행

```bash
./build.sh          # swift build + SoundMix.app 번들 조립 + ad-hoc 서명
open build/SoundMix.app
```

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

## 무엇이 잡히고 안 잡히나 (실측 확인)

| 소리 | 잡히는 곳 | 비고 |
|---|---|---|
| 일반 앱 자체 재생 (브라우저, 음악 앱 등) | 해당 앱 행 | 헬퍼 프로세스(예: Chrome Helper)는 본체로 묶임 |
| **알림 배너 사운드** (cmux 등 모든 앱의 알림) | **System Sounds 행** | 알림음은 보낸 앱이 아니라 systemsoundserverd가 재생함 — 앱별 분리 불가. 특정 앱 알림음만 끄려면 시스템 설정 > 알림 > 해당 앱 > "알림 사운드 재생" 끄기 |
| 시스템 경고음, 인터페이스 효과음 | System Sounds 행 | 알림음과 한 묶음 |
| **CLI 재생** (afplay, peon-ping 등) | **안 잡힘** | 번들 ID 없는 단명 프로세스라 목록에 뜨지 않음. peon-ping은 `peon volume 0.3`처럼 자체 볼륨 설정 사용 |
| 메뉴바 전용(액세서리) 앱의 자체 재생 | 안 잡힘 | 현재 목록 필터가 일반(Foreground) 앱만 표시 |
| **같은 앱의 다중 인스턴스** (예: Chrome 2개) | 한 묶음 | 번들 ID 단위 그룹핑이라 행이 여러 개 떠도 같은 컨트롤이며 함께 조절됨 |
| 브라우저 탭별 조절 | 불가 | 브라우저가 내부에서 이미 믹싱 후 출력 — Core Audio로 분리 불가(확장 프로그램 영역) |

## 동작 원리

1. `kAudioHardwarePropertyProcessObjectList`로 오디오 클라이언트를 연 앱을 열거해 메뉴바 패널에 나열한다.
2. 슬라이더를 100%에서 처음 움직이면 그 앱의 프로세스들에 `CATapDescription(muteBehavior: .mutedWhenTapped)` 탭을 생성한다 — 앱의 원본 출력은 음소거되고 샘플이 우리 쪽으로 들어온다.
3. 탭 전용 private aggregate device의 IOProc이 샘플을 락프리 링버퍼에 쓰고, 별도 HAL Output AudioUnit이 링버퍼를 읽어 **게인을 곱한 뒤** 현재 기본 출력장치로 재생한다. 슬라이더 = 게인.
4. 한 번도 조절하지 않은 앱은 아예 탭하지 않아 네이티브 오디오 경로를 그대로 유지한다. 단, 한 번이라도 조절한 앱은 슬라이더를 100%로 되돌려도 앱이 종료될 때까지 탭이 유지된다(게인 1.0 투명 통과) — 전환 시 소리 끊김을 첫 조작 1회로 제한하기 위한 설계다.

출력장치를 aggregate에 중첩하지 않고 독립 AUHAL로 재생하는 구조(링버퍼 + Catmull-Rom 드리프트 보정)는 [Fabar](https://github.com/gigaptera/fabar)(MIT)의 검증된 설계를 가져온 것이다. USB/Thunderbolt/멀티아웃 장치를 재구성하지 않아 왜곡이 없다.

## 프로토타입 한계

- ad-hoc 서명이라 **재빌드하면 TCC 권한을 다시 물어볼 수 있다** (서명 identity가 매번 바뀜).
- 출력장치 변경/절전 해제 시 탭 세션을 통째로 재구성한다 — 짧은 소리 끊김이 있을 수 있다 (FineTune처럼 듀얼탭 크로스페이드로 개선 가능).
- 볼륨은 앱 재시작 시 초기화된다 (영속화 미구현).
- 같은 앱 다중 인스턴스의 개별 조절은 미구현 — PID 부모 체인 기반 인스턴스 그룹핑으로 확장 가능.
- afplay 등 익명 프로세스를 묶는 "Other" 행 미구현 — 글로벌 탭(`initStereoGlobalTapButExcludeProcesses`)으로 추가 가능.
- 부스트(>100%), EQ, 앱별 출력장치 라우팅은 미구현 — process tap 구조상 모두 추가 가능.
- **Background Music과 동시 사용 주의**: 가상 장치가 기본 출력을 점유하면 SoundMix의 재생 경로와 겹칠 수 있다.

## 크레딧

- 오디오 코어(`Sources/SoundMix/Audio/`)와 앱 모니터는 [Fabar](https://github.com/gigaptera/fabar) (MIT License, Copyright (c) 2024-2026 Gigaptera)에서 어댑테이션.
- process tap 패턴의 원전: [AudioCap](https://github.com/insidegui/AudioCap) (BSD-2), Apple "[Capturing system audio with Core Audio taps](https://developer.apple.com/documentation/coreaudio/capturing-system-audio-with-core-audio-taps)".
