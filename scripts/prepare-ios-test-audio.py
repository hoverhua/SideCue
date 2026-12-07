#!/usr/bin/env python3
"""Generate the five local speech fixtures for SideCue's iOS unit tests on macOS."""

import array
import math
from pathlib import Path
import random
import subprocess
import tempfile
import wave

RATE = 16_000
TESTS = Path(__file__).resolve().parent.parent / "iOS" / "Tests"
TINGTING = "Tingting"
EDDY = "Eddy (中文（中国大陆）)"
MEIJIA = "Meijia (中文（台湾）)"


def write_wav(path, samples):
    with wave.open(str(path), "wb") as audio:
        audio.setparams((1, 2, RATE, 0, "NONE", "not compressed"))
        audio.writeframes(samples.tobytes())


def silence(frames):
    return array.array("h", [0]) * frames


def speak(work, name, voice, text, speed=None, direct=False):
    wav = work / (name + ".wav")
    output = wav if direct else wav.with_suffix(".aiff")
    args = ["say", "-v", voice, "-o", str(output)]
    if speed is not None:
        args.extend(["-r", str(speed)])
    if direct:
        args.extend(["--file-format=WAVE", "--data-format=LEI16@16000"])
    subprocess.run(args + [text], check=True)
    if not direct:
        subprocess.run(["afconvert", "-f", "WAVE", "-d", "LEI16@16000", "-c", "1",
                        str(output), str(wav)], check=True)
    with wave.open(str(wav)) as audio:
        if audio.getparams()[:3] != (1, 2, RATE):
            raise ValueError("Expected mono 16 kHz signed 16-bit audio for " + name)
        return array.array("h", audio.readframes(audio.getnframes()))


def trim(samples, before, after, threshold=120, window=1):
    indices = [i for i in range(0, len(samples), window)
               if any(abs(s) > threshold for s in samples[i:i + window])]
    if not indices:
        raise ValueError("Speech synthesizer produced no audible samples")
    return samples[max(0, indices[0] - before):indices[-1] + window + after]


def encode(work, name, samples, codec, *flags):
    source = work / (name + "-mix.wav")
    output = work / (name + ".m4a")
    write_wav(source, samples)
    subprocess.run(["afconvert", "-f", "m4af", "-d", codec, *flags,
                    str(source), str(output)], check=True)
    return output


def mandarin(work):
    question = speak(work, "question", EDDY, "你好，请问你什么时候可以开始工作？", direct=True)
    reply = speak(work, "reply", TINGTING, "我决定星期三开始工作，因为我的设备需要周二才能送到。", direct=True)
    slots = array.array("h")
    reading = "这一次我们可以先在会议室讨论一下。"
    voices = [(TINGTING, "大家好，今天我想和大家聊聊下周的工作安排。"),
              (EDDY, reading), (TINGTING, reading), (MEIJIA, reading)]
    for index, (voice, phrase) in enumerate(voices):
        samples = speak(work, "voice-" + str(index), voice, phrase, speed=180, direct=True)
        if not 0 < len(samples) <= 6 * RATE:
            raise ValueError("Speech must fit in its six-second speaker-identification slot")
        slots.extend(samples + silence(6 * RATE - len(samples)))
    return [encode(work, "MandarinQuestion", question, "aac"),
            encode(work, "MandarinReply", reply, "aac"),
            encode(work, "MandarinSpeakerCheck", slots, "aac", "-b", "40000")]


def kafka(work):
    english = speak(work, "kafka-en", "Samantha", "Kafka", 170)
    tail = speak(work, "kafka-zh", TINGTING, "的可用性是什么？", 175)
    question = (silence(320) + trim(english, 160, 160, 110, 240)
                + trim(tail, 160, 160, 110, 240) + silence(800))
    exam = speak(work, "exam", TINGTING, "面试考不考可用性设计？", 175)
    author = speak(work, "author", TINGTING, "卡夫卡的小说叫什么？", 175)
    path = work / "KafkaInterview.wav"
    write_wav(path, question + silence(24000) + exam + silence(24000) + author)
    return path


def variant(samples, speed, snr):
    rng = random.Random(17)
    rms = math.sqrt(sum(v * v for v in samples) / len(samples))
    deviation = rms / (10 ** (snr / 20))
    result = array.array("h")
    for frame in range(int((len(samples) - 1) / speed)):
        position = frame * speed
        i = int(position)
        value = samples[i] + (samples[i + 1] - samples[i]) * (position - i)
        result.append(max(-32768, min(32767, round(value + rng.gauss(0, deviation)))))
    return result


def database(work):
    mysql = speak(work, "mysql-en", "Samantha", "MySQL")
    tail = speak(work, "mysql-zh", TINGTING, "的事务隔离级别有哪些？")
    q = (silence(800) + trim(mysql, 320, 320) + silence(480)
         + trim(tail, 320, 320) + silence(3200))
    sql = speak(work, "sql-en", "Samantha", "S Q L")
    plan = speak(work, "sql-zh", TINGTING, "查询的执行计划怎么看")
    second = trim(sql, 560, 480) + silence(120) + trim(plan, 560, 480)
    control = speak(work, "control", TINGTING, "新事物的出现要结合客观条件来看")
    turns = [q, variant(q, 1.06, 26), variant(q, 0.94, 30), second, control]
    joined = array.array("h")
    for turn in turns:
        if joined:
            joined.extend(silence(20000))
        joined.extend(turn)
    return encode(work, "DatabaseInterview", joined, "alac")


def main():
    # Stage the entire set before replacing fixtures so a missing voice can be retried.
    with tempfile.TemporaryDirectory(dir=TESTS.parent) as directory:
        work = Path(directory)
        outputs = mandarin(work) + [kafka(work), database(work)]
        for path in outputs:
            path.replace(TESTS / path.name)
    print("Generated five local speech fixtures in iOS/Tests.")


if __name__ == "__main__":
    main()
