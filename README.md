# Kasuku Live video converter

Turns one uploaded video into 720p + 480p HLS (6-second pieces, AES-128 locked) and a poster, for the Kasuku Live app's library.

- Started only by the Kasuku newsroom (`workflow_dispatch` with a media id). It never sees show names.
- The original is fetched from, and the results are handed back to, the newsroom over links signed with `ENCODER_SECRET` (a repository secret). This repository holds no keys, videos or keys to the videos.
- The lock key is made fresh for each video on the runner, sent once to the newsroom and never stored here or printed.

Public so the conversion minutes are free. Nothing in it is private.
