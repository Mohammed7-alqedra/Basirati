# Basirati AI

An Android assistive application developed using Flutter and Dart to support visually impaired users.

## Current Features

- General object detection using YOLO11n.
- Campus object detection using Campus14.
- Stair direction and handrail detection.
- Currency recognition.
- Room number recognition using OCR.
- Distance estimation through the Render backend.
- Voice feedback, danger-zone vibration and warning sounds.

## Architecture

The Flutter application performs object detection locally and sends camera images and detection coordinates to the Render backend for distance estimation.

Render endpoint:
https://basirati-depth-test.onrender.com

## Project Structure

- android/ - Android configuration and native integration.
- assets/ - AI models, labels and warning sounds.
- lib/ - Application source code.
- render_backend/ - Distance estimation API and model inference.
- test/ - Automated tests.

## Running the Application

flutter pub get
flutter run

## Testing

flutter analyze
flutter test
