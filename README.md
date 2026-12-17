s

## Update: privacy — files are deleted from the Cloud GPU after saving

- After a picture or video is fully saved on the phone, the app calls POST /mace/delete
  with every file of that job: the outputs, the uploaded pictures (avatar crop, face
  reference, edit / mask images, start frames, Wan / extend frames) and the video parts.
  Then it calls POST /history {"delete": [...]} for every prompt of the job.
- Multi-part jobs (Wan 10 / 15 s, Extend, upscale + refine, avatar hires) are deleted only
  when the whole job is finished and saved.
- Files on the server are never reused. Every later step (chat edit / remix, Edit, Upscale,
  Animate, Extend, face reference, avatar crop / hires) uploads again from the phone, and
  retries the upload once before showing an error.
- Deletes that fail are kept on the phone and retried before the next request to that
  server. A server without the add-on (404) is skipped silently, and its history is still
  cleared.
- Info shows "Deleted from server: yes / pending / not supported".
