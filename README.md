Study Highlight App

PDF 위에 펜 및 형광펜으로 표시한 구간을 기반으로, 선택한 재료 박스를 OCR로 추출하고 OpenAI를 통해 복습용 스토리 노트를 생성하는 Flutter 앱 및 FastAPI 서버입니다.

구성

study_highlight_app (Flutter)

study_highlight_server (FastAPI)

1) 요구 사항
공통

Git

인터넷 연결 (OpenAI 호출용)

앱(Flutter)

Flutter SDK 설치

Android Studio 또는 Android SDK (에뮬레이터 실행용)

Android Emulator 또는 실제 Android 디바이스

서버(FastAPI)

Python 3.10 이상 권장

Windows 환경 기준 안내

2) 서버 실행 방법 (FastAPI)
2-1. 프로젝트 이동
cd /d C:\Users\wjdgu\dev\study_highlight_server

2-2. 가상환경 생성 및 활성화
python -m venv .venv
.venv\Scripts\activate

2-3. 패키지 설치
python -m pip install -r requirements.txt

2-4. 환경변수 설정 (중요)

루트에 .env 파일을 만들고 아래처럼 설정합니다.
주의: .env는 커밋하지 않습니다.

예시

OPENAI_API_KEY=여기에_본인키
TESSERACT_CMD=C:\Program Files\Tesseract-OCR\tesseract.exe


OPENAI_API_KEY 필수

TESSERACT_CMD는 PC에 Tesseract를 설치했고 PATH가 안 잡힌 경우에만 설정

2-5. 서버 실행

개발용

python -m uvicorn main:app --host 0.0.0.0 --port 8000 --reload


정상 실행 확인

콘솔에 Uvicorn running on http://0.0.0.0:8000 출력

브라우저에서 http://127.0.0.1:8000/docs 접속 가능

3) 앱 실행 방법 (Flutter)
3-1. 프로젝트 이동
cd /d C:\Users\wjdgu\dev\study_highlight_app

3-2. 의존성 설치
flutter pub get

3-3. 서버 주소 설정 (중요)

lib/main.dart 안에 있는 아래 값을 환경에 맞게 맞춥니다.

Android Emulator 사용 시

final String serverBase = "http://10.0.2.2:8000";


실제 Android 디바이스 사용 시

final String serverBase = "http://<PC의로컬IP>:8000";


PC 로컬 IP 확인 (Windows)

ipconfig


예를 들어 PC IP가 192.168.0.12이면 아래처럼 설정합니다.

final String serverBase = "http://192.168.0.12:8000";


주의사항

실제 디바이스는 PC와 같은 와이파이에 연결되어 있어야 합니다

방화벽에서 8000 포트를 차단하면 연결 실패합니다

3-4. 실행
flutter run

4) 사용 흐름 요약

앱에서 PDF 열기

형광펜으로 구간 표시 (색상별 모드 매핑)

오른쪽 패널에서 "스토리 만들기" 클릭

재료 박스 선택 후 "만들기" 클릭

서버가 OCR 및 OpenAI 호출 후 결과 반환

앱에 스토리 카드가 누적되고 뷰어로 확인 가능

5) API 엔드포인트

POST /ai/story

입력: 페이지 이미지 base64 또는 PDF base64, 선택 구간(rect) 목록, 모드 및 사용자 프롬프트

처리: 구간별 OCR 후 프롬프트 구성 및 OpenAI 결과 생성

출력: 스토리 텍스트

6) 트러블슈팅
6-1. 앱에서 "연결 실패"가 뜸

에뮬레이터면 10.0.2.2:8000 맞는지 확인

실디바이스면 PC 로컬 IP로 설정했는지 확인

서버가 --host 0.0.0.0로 떠 있는지 확인

Windows 방화벽에서 8000 포트 허용 필요

6-2. OCR 결과가 비거나 이상함

Tesseract 설치 여부 확인

TESSERACT_CMD 경로가 맞는지 확인

ocr_lang가 eng+kor로 요청되는지 확인

캡처 방식에서 플랫폼 뷰 캡처가 막히면 실패할 수 있음 (현재 코드는 캡처 기반)

6-3. OpenAI 오류

OPENAI_API_KEY가 환경변수로 정상 로드되는지 확인

키가 노출되었으면 즉시 폐기 및 재발급 권장

7) 보안 주의사항

.env 및 API Key는 절대 커밋하지 않습니다

레포에 키가 한번이라도 올라갔다면 즉시 키 폐기 후 재발급을 권장합니다
