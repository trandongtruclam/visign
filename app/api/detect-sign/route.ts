import { randomUUID } from "crypto";

import { NextRequest, NextResponse } from "next/server";

const MODEL_SERVER_URL =
  process.env.MODEL_SERVER_URL || "http://localhost:8000";
const MODEL_TIMEOUT_MS = Number(process.env.MODEL_TIMEOUT_MS || 15000);
const MAX_VIDEO_BYTES = Number(process.env.MAX_VIDEO_BYTES || 20 * 1024 * 1024);
const MIN_CONFIDENCE = Number(process.env.MIN_CONFIDENCE || 50);
// Random mock results hide outages from users and monitoring; opt-in for local UI work only.
const MOCK_FALLBACK = process.env.MODEL_MOCK_FALLBACK === "true";

type Prediction = { label: string; probability: number };

// Normalize signs for comparison (remove accents, lowercase, trim).
// Model labels are file names, so "là gì?" is stored as "là gì_".
const normalizeSign = (sign: string) =>
  sign
    .toLowerCase()
    .normalize("NFD")
    .replace(/[̀-ͯ]/g, "")
    .replace(/đ/g, "d")
    .replace(/[^\p{L}\p{N}]+/gu, " ")
    .trim();

export async function POST(req: NextRequest) {
  const requestId = req.headers.get("x-request-id") || randomUUID();
  let targetSign = "";

  try {
    const formData = await req.formData();
    const video = formData.get("video") as Blob | null;
    targetSign = (formData.get("targetSign") as string) || "";

    if (!video || !targetSign) {
      return NextResponse.json(
        { error: "Missing required fields", requestId },
        { status: 400 }
      );
    }
    if (video.size > MAX_VIDEO_BYTES) {
      return NextResponse.json(
        { error: "Video too large", requestId },
        { status: 413 }
      );
    }

    // Create FormData for FastAPI server
    const modelFormData = new FormData();
    modelFormData.append("file", video, "video.webm");
    // Only used for per-sign accuracy metrics.
    modelFormData.append("target_sign", targetSign);

    const response = await fetch(`${MODEL_SERVER_URL}/api/predict`, {
      method: "POST",
      body: modelFormData,
      headers: { "X-Request-ID": requestId },
      signal: AbortSignal.timeout(MODEL_TIMEOUT_MS),
    });

    if (!response.ok) {
      // 4xx from the model server = unusable input (too short, no frames...): tell the learner.
      const status = response.status >= 500 ? 502 : 422;
      console.warn(
        JSON.stringify({ requestId, event: "model_error", status: response.status })
      );
      return NextResponse.json(
        { error: "Model could not analyze the video", requestId },
        { status }
      );
    }

    const result: { predictions: Prediction[]; model_version?: string } =
      await response.json();
    const topPrediction = result.predictions[0];
    const detectedSign = topPrediction?.label ?? "";
    const confidence = Math.round(topPrediction?.probability ?? 0);

    // Correct only if the detected sign matches the target AND confidence is sufficient.
    const isCorrect =
      normalizeSign(detectedSign) === normalizeSign(targetSign) &&
      confidence >= MIN_CONFIDENCE;

    console.log(
      JSON.stringify({
        requestId,
        event: "sign_detected",
        modelVersion: result.model_version,
        isCorrect,
        confidence,
      })
    );

    return NextResponse.json({
      isCorrect,
      confidence,
      detectedSign,
      modelVersion: result.model_version,
      requestId,
      allPredictions: result.predictions,
    });
  } catch (error) {
    const timedOut = error instanceof Error && error.name === "TimeoutError";
    console.error(
      JSON.stringify({
        requestId,
        event: timedOut ? "model_timeout" : "model_unavailable",
        error: error instanceof Error ? error.name : "unknown",
      })
    );

    if (MOCK_FALLBACK) {
      return NextResponse.json({
        isCorrect: Math.random() > 0.4,
        confidence: Math.floor(Math.random() * 30) + 70,
        detectedSign: targetSign || "Unknown",
        mock: true,
        requestId,
        allPredictions: [{ label: targetSign || "Unknown", probability: 75 }],
      });
    }

    return NextResponse.json(
      {
        error: timedOut ? "Model server timeout" : "Model server unavailable",
        requestId,
      },
      { status: timedOut ? 504 : 503 }
    );
  }
}

/**
 * Calls the FastAPI inference service (ai-model/). Locally:
 *   cd ai-model && uvicorn app:app --port 8000
 * In Kubernetes MODEL_SERVER_URL=http://model-api:8000 (Service discovery).
 */
