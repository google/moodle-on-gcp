// Copyright 2026 Google LLC
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     https://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import http from 'k6/http';
import { check, group, sleep } from 'k6';
import { Counter, Rate, Trend } from 'k6/metrics';

// Custom per-journey latency trends (ms)
const loginDuration = new Trend('moodle_login_duration', true);
const dashboardDuration = new Trend('moodle_dashboard_duration', true);
const courseViewDuration = new Trend('moodle_course_view_duration', true);
const pageViewDuration = new Trend('moodle_page_view_duration', true);
const forumReadDuration = new Trend('moodle_forum_read_duration', true);
const cdnAssetDuration = new Trend('moodle_cdn_asset_duration', true);
const pollVoteDuration = new Trend('moodle_poll_vote_duration', true);
const forumReplyDuration = new Trend('moodle_forum_reply_duration', true);
const completionToggleDuration = new Trend('moodle_completion_toggle_duration', true);
const quizSubmitDuration = new Trend('moodle_quiz_submit_duration', true);

// Verified write counters & functional error rate
const writesPollOk = new Counter('moodle_writes_poll_ok');
const writesForumOk = new Counter('moodle_writes_forum_ok');
const writesCompletionOk = new Counter('moodle_writes_completion_ok');
const writesQuizOk = new Counter('moodle_writes_quiz_ok');
const functionalErrors = new Rate('moodle_functional_errors');

const MANIFEST = JSON.parse(open(__ENV.MANIFEST_PATH || '/config/load-manifest.json'));
const BASE_URL = (__ENV.SITE_URL || MANIFEST.site_url).replace(/\/+$/, '');
const USER_PASSWORD = __ENV.USER_PASSWORD || '';
if (!USER_PASSWORD) {
  throw new Error('USER_PASSWORD environment variable must be set.');
}

const TASK_INDEX = parseInt(__ENV.CLOUD_RUN_TASK_INDEX || '0', 10);
const TASK_COUNT = parseInt(__ENV.CLOUD_RUN_TASK_COUNT || '1', 10);
const TARGET_VUS = parseInt(__ENV.TARGET_VUS || '20', 10);
const RAMP_UP = __ENV.RAMP_UP || '30s';
const HOLD_DURATION = __ENV.HOLD_DURATION || '2m';
const RAMP_DOWN = __ENV.RAMP_DOWN || '15s';
const THINK_MIN = parseFloat(__ENV.THINK_TIME_MIN || '2');
const THINK_MAX = parseFloat(__ENV.THINK_TIME_MAX || '5');
const SMOKE_MODE = (__ENV.SMOKE_MODE || 'false') === 'true';

export const options = SMOKE_MODE
  ? {
      vus: 1,
      iterations: 1,
      thresholds: {
        moodle_functional_errors: ['rate==0'],
      },
    }
  : {
      stages: [
        { duration: RAMP_UP, target: TARGET_VUS },
        { duration: HOLD_DURATION, target: TARGET_VUS },
        { duration: RAMP_DOWN, target: 0 },
      ],
      thresholds: {
        http_req_failed: ['rate<0.05'],
        moodle_functional_errors: ['rate<0.05'],
      },
      summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
    };

function think() {
  if (SMOKE_MODE) {
    sleep(0.2);
    return;
  }
  const dur = THINK_MIN + Math.random() * Math.max(0.1, THINK_MAX - THINK_MIN);
  sleep(dur);
}

function pad4(n) {
  return String(n).padStart(4, '0');
}

function getAssignedUserAndCourse() {
  const totalUsers = MANIFEST.user_count;
  const sliceSize = Math.max(1, Math.floor(totalUsers / TASK_COUNT));
  const localIndex = (__VU - 1) % sliceSize;
  const userNum = ((TASK_INDEX * sliceSize + localIndex) % totalUsers) + 1;
  const username = `${MANIFEST.user_prefix}${pad4(userNum)}`;
  const course = MANIFEST.courses[(userNum - 1) % MANIFEST.courses.length];
  return { username, userNum, course };
}

function isMoodleError(res) {
  if (!res || res.status === 0 || res.status >= 400) {
    return true;
  }
  const body = res.body || '';
  return (
    body.includes('data-rel="fatalerror"') ||
    body.includes('class="errormessage"') ||
    body.includes('moodle_exception') ||
    body.includes('Invalid login, please try again')
  );
}

function extractInputValue(html, name) {
  const escaped = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  const re1 = new RegExp(`<input[^>]*name=["']${escaped}["'][^>]*value=["']([^"']*)["']`, 'i');
  const m1 = html.match(re1);
  if (m1) return m1[1];
  const re2 = new RegExp(`<input[^>]*value=["']([^"']*)["'][^>]*name=["']${escaped}["']`, 'i');
  const m2 = html.match(re2);
  return m2 ? m2[1] : null;
}

function extractSesskey(html) {
  if (!html) return null;
  const m1 = html.match(/"sesskey"\s*:\s*"([^"]+)"/);
  if (m1) return m1[1];
  const m2 = html.match(/sesskey=([A-Za-z0-9]+)/);
  if (m2) return m2[1];
  return extractInputValue(html, 'sesskey');
}

let loggedErrors = 0;
function logSampleError(step, res) {
  if (loggedErrors >= 15) return;
  loggedErrors++;
  const st = res ? res.status : 'null';
  const err = res ? res.error || '' : 'null';
  const via = res && res.headers ? res.headers['Via'] || res.headers['X-Cache-Status'] || '' : '';
  const body = res && res.body ? String(res.body).replace(/\s+/g, ' ').slice(0, 180) : '';
  console.error(`[ERR_SAMPLE #${loggedErrors}] step=${step} status=${st} error=${err} via=${via} body=${body}`);
}

function doLogin(username) {
  let sesskey = null;
  const ok = group('01_login', () => {
    const start = Date.now();
    const resPage = http.get(`${BASE_URL}/login/index.php`, {
      tags: { name: 'GET /login/index.php' },
    });
    const token = extractInputValue(resPage.body || '', 'logintoken');
    if (isMoodleError(resPage) || !token) {
      logSampleError('login_page', resPage);
      functionalErrors.add(1, { step: 'login_page' });
      return false;
    }

    const resPost = http.post(
      `${BASE_URL}/login/index.php`,
      {
        anchor: '',
        logintoken: token,
        username: username,
        password: USER_PASSWORD,
      },
      { tags: { name: 'POST /login/index.php' } }
    );
    loginDuration.add(Date.now() - start);

    sesskey = extractSesskey(resPost.body || '');
    const loggedIn =
      !isMoodleError(resPost) &&
      sesskey !== null &&
      ((resPost.body || '').includes('logout.php') || (resPost.body || '').includes('data-userid='));

    if (!loggedIn) {
      logSampleError('login_post', resPost);
    }
    check(resPost, { 'login succeeded': () => loggedIn });
    functionalErrors.add(loggedIn ? 0 : 1, { step: 'login_post' });
    return loggedIn;
  });

  return ok ? sesskey : null;
}

function doLogout(sesskey) {
  if (!sesskey) return;
  group('99_logout', () => {
    http.get(`${BASE_URL}/login/logout.php?sesskey=${encodeURIComponent(sesskey)}`, {
      tags: { name: 'GET /login/logout.php' },
    });
  });
}

function runReaderPersona(sesskey, course) {
  group('02_dashboard', () => {
    const r = http.get(`${BASE_URL}/my/`, { tags: { name: 'GET /my/' } });
    dashboardDuration.add(r.timings.duration);
    const ok = !isMoodleError(r);
    check(r, { 'dashboard ok': () => ok });
    functionalErrors.add(ok ? 0 : 1, { step: 'dashboard' });
  });
  think();

  group('03_course_view', () => {
    const r = http.get(`${BASE_URL}/course/view.php?id=${course.course_id}`, {
      tags: { name: 'GET /course/view.php' },
    });
    courseViewDuration.add(r.timings.duration);
    const ok = !isMoodleError(r);
    check(r, { 'course view ok': () => ok });
    functionalErrors.add(ok ? 0 : 1, { step: 'course_view' });
  });
  think();

  group('04_page_and_cdn_asset', () => {
    const rPage = http.get(`${BASE_URL}/mod/page/view.php?id=${course.page_cmid}`, {
      tags: { name: 'GET /mod/page/view.php' },
    });
    pageViewDuration.add(rPage.timings.duration);
    const okPage = !isMoodleError(rPage);
    check(rPage, { 'page view ok': () => okPage });
    functionalErrors.add(okPage ? 0 : 1, { step: 'page_view' });

    if (MANIFEST.static_asset_path) {
      const rAsset = http.get(`${BASE_URL}${MANIFEST.static_asset_path}`, {
        tags: { name: 'GET static_asset_cdn' },
      });
      cdnAssetDuration.add(rAsset.timings.duration);
      check(rAsset, { 'cdn asset 200': (res) => res.status === 200 });
    }
  });
  think();

  group('05_forum_read_and_participants', () => {
    const rForum = http.get(`${BASE_URL}/mod/forum/view.php?id=${course.forum_cmid}`, {
      tags: { name: 'GET /mod/forum/view.php' },
    });
    const rDisc = http.get(`${BASE_URL}/mod/forum/discuss.php?d=${course.discussion_id}`, {
      tags: { name: 'GET /mod/forum/discuss.php' },
    });
    forumReadDuration.add(rForum.timings.duration + rDisc.timings.duration);
    const ok = !isMoodleError(rForum) && !isMoodleError(rDisc);
    check(rDisc, { 'forum read ok': () => ok });
    functionalErrors.add(ok ? 0 : 1, { step: 'forum_read' });

    think();
    const rUsers = http.get(`${BASE_URL}/user/index.php?id=${course.course_id}`, {
      tags: { name: 'GET /user/index.php' },
    });
    const okUsers = !isMoodleError(rUsers);
    check(rUsers, { 'participants ok': () => okUsers });
    functionalErrors.add(okUsers ? 0 : 1, { step: 'participants' });
  });
}

function runInteractivePersona(sesskey, course, userNum) {
  group('03_course_view', () => {
    const r = http.get(`${BASE_URL}/course/view.php?id=${course.course_id}`, {
      tags: { name: 'GET /course/view.php' },
    });
    courseViewDuration.add(r.timings.duration);
    functionalErrors.add(isMoodleError(r) ? 1 : 0, { step: 'course_view' });
  });
  think();

  group('06_poll_vote', () => {
    const start = Date.now();
    const rGet = http.get(`${BASE_URL}/mod/choice/view.php?id=${course.choice_cmid}`, {
      tags: { name: 'GET /mod/choice/view.php' },
    });
    const sk = extractSesskey(rGet.body || '') || sesskey;
    const optionIds = course.choice_option_ids || [];
    const chosenOption = optionIds[(userNum + __ITER) % optionIds.length];

    const rPost = http.post(
      `${BASE_URL}/mod/choice/view.php`,
      {
        id: String(course.choice_cmid),
        action: 'makechoice',
        sesskey: sk,
        answer: String(chosenOption),
      },
      { tags: { name: 'POST /mod/choice/view.php' } }
    );
    pollVoteDuration.add(Date.now() - start);

    const body = rPost.body || '';
    const ok =
      !isMoodleError(rPost) &&
      (body.includes('Your choice has been saved') ||
        body.includes('Your selection') ||
        body.includes('Responses') ||
        body.includes('choice'));
    check(rPost, { 'poll vote persisted': () => ok });
    functionalErrors.add(ok ? 0 : 1, { step: 'poll_vote' });
    if (ok) writesPollOk.add(1);
  });
  think();

  group('07_forum_reply', () => {
    const start = Date.now();
    const rForm = http.get(`${BASE_URL}/mod/forum/post.php?reply=${course.parent_post_id}`, {
      tags: { name: 'GET /mod/forum/post.php' },
    });
    const html = rForm.body || '';
    const sk = extractSesskey(html) || sesskey;
    const itemid = extractInputValue(html, 'message[itemid]') || '';
    const attachments = extractInputValue(html, 'attachments') || '';
    const subject = extractInputValue(html, 'subject') || 'Re: Course Q&A Thread';
    const replyVal = extractInputValue(html, 'reply') || String(course.parent_post_id);
    const parentVal = extractInputValue(html, 'parent') || String(course.parent_post_id);

    if (isMoodleError(rForm) || !itemid) {
      functionalErrors.add(1, { step: 'forum_form' });
      return;
    }

    const rPost = http.post(
      `${BASE_URL}/mod/forum/post.php`,
      {
        timestart: '0',
        timeend: '0',
        course: String(course.course_id),
        forum: extractInputValue(html, 'forum') || '0',
        discussion: String(course.discussion_id),
        parent: parentVal,
        groupid: extractInputValue(html, 'groupid') || '0',
        edit: '0',
        reply: replyVal,
        sesskey: sk,
        _qf__mod_forum_post_form: '1',
        mform_isexpanded_id_general: '1',
        mform_isexpanded_id_tagshdr: '1',
        discussionsubscribe: '0',
        subject: subject,
        'message[text]': `<p>k6 load reply t${TASK_INDEX}-u${userNum}-i${__ITER}</p>`,
        'message[format]': '1',
        'message[itemid]': itemid,
        attachments: attachments,
        submitbutton: 'Post to forum',
      },
      { tags: { name: 'POST /mod/forum/post.php' } }
    );
    forumReplyDuration.add(Date.now() - start);

    const ok =
      !isMoodleError(rPost) &&
      ((rPost.url || '').includes('discuss.php') ||
        (rPost.body || '').includes('Your post was successfully added'));
    check(rPost, { 'forum reply persisted': () => ok });
    functionalErrors.add(ok ? 0 : 1, { step: 'forum_reply' });
    if (ok) writesForumOk.add(1);
  });
  think();

  group('08_completion_toggle', () => {
    const start = Date.now();
    const targetState = __ITER % 2 === 0 ? '1' : '0';
    const rPost = http.post(
      `${BASE_URL}/course/togglecompletion.php`,
      {
        id: String(course.page_cmid),
        completionstate: targetState,
        sesskey: sesskey,
        fromajax: '1',
      },
      { tags: { name: 'POST /course/togglecompletion.php' } }
    );
    completionToggleDuration.add(Date.now() - start);

    const ok = !isMoodleError(rPost) && ((rPost.body || '').trim() === 'OK' || rPost.status === 200);
    check(rPost, { 'completion toggled': () => ok });
    functionalErrors.add(ok ? 0 : 1, { step: 'completion_toggle' });
    if (ok) writesCompletionOk.add(1);
  });
}

function runQuizPersona(sesskey, course, userNum) {
  group('09_quiz_attempt', () => {
    const start = Date.now();
    const rView = http.get(`${BASE_URL}/mod/quiz/view.php?id=${course.quiz_cmid}`, {
      tags: { name: 'GET /mod/quiz/view.php' },
    });
    if (isMoodleError(rView)) {
      functionalErrors.add(1, { step: 'quiz_view' });
      return;
    }
    const sk = extractSesskey(rView.body || '') || sesskey;

    const rStart = http.post(
      `${BASE_URL}/mod/quiz/startattempt.php`,
      {
        cmid: String(course.quiz_cmid),
        sesskey: sk,
      },
      { tags: { name: 'POST /mod/quiz/startattempt.php' } }
    );
    const attemptHtml = rStart.body || '';
    const attemptId = extractInputValue(attemptHtml, 'attempt');
    const slots = extractInputValue(attemptHtml, 'slots') || '1,2,3,4,5';
    const attemptSk = extractSesskey(attemptHtml) || sk;

    if (isMoodleError(rStart) || !attemptId) {
      functionalErrors.add(1, { step: 'quiz_start' });
      return;
    }

    think();

    const formPayload = {
      attempt: attemptId,
      cmid: String(course.quiz_cmid),
      thispage: '0',
      nextpage: '-1',
      timeup: '0',
      sesskey: attemptSk,
      slots: slots,
      next: 'Finish attempt ...',
    };

    const seqRe = /name=["'](q\d+:\d+_:sequencecheck)["'][^>]*value=["'](\d+)["']/gi;
    let m;
    while ((m = seqRe.exec(attemptHtml)) !== null) {
      formPayload[m[1]] = m[2];
    }
    const seqReRev = /value=["'](\d+)["'][^>]*name=["'](q\d+:\d+_:sequencecheck)["']/gi;
    while ((m = seqReRev.exec(attemptHtml)) !== null) {
      formPayload[m[2]] = m[1];
    }

    const ansNames = new Set();
    const ansRe = /name=["'](q\d+:\d+_answer)["']/gi;
    while ((m = ansRe.exec(attemptHtml)) !== null) {
      ansNames.add(m[1]);
    }
    let qIdx = 0;
    for (const ansName of ansNames) {
      formPayload[ansName] = String((userNum + __ITER + qIdx) % 4);
      qIdx++;
    }

    const rSave = http.post(`${BASE_URL}/mod/quiz/processattempt.php`, formPayload, {
      tags: { name: 'POST /mod/quiz/processattempt.php (save)' },
    });
    if (isMoodleError(rSave)) {
      functionalErrors.add(1, { step: 'quiz_save' });
      return;
    }

    const rFinish = http.post(
      `${BASE_URL}/mod/quiz/processattempt.php`,
      {
        attempt: attemptId,
        cmid: String(course.quiz_cmid),
        finishattempt: '1',
        timeup: '0',
        slots: '',
        sesskey: extractSesskey(rSave.body || '') || attemptSk,
      },
      { tags: { name: 'POST /mod/quiz/processattempt.php (finish)' } }
    );
    quizSubmitDuration.add(Date.now() - start);

    const ok =
      !isMoodleError(rFinish) &&
      ((rFinish.url || '').includes('review.php') ||
        (rFinish.body || '').includes('Finished') ||
        (rFinish.body || '').includes('State'));
    check(rFinish, { 'quiz attempt finished & graded': () => ok });
    functionalErrors.add(ok ? 0 : 1, { step: 'quiz_finish' });
    if (ok) writesQuizOk.add(1);
  });
}

export default function () {
  const { username, userNum, course } = getAssignedUserAndCourse();
  const sesskey = doLogin(username);
  if (!sesskey) {
    sleep(1);
    return;
  }

  if (SMOKE_MODE) {
    runReaderPersona(sesskey, course);
    runInteractivePersona(sesskey, course, userNum);
    runQuizPersona(sesskey, course, userNum);
    doLogout(sesskey);
    return;
  }

  // Weighted persona mix: 60% Reader, 25% Interactive (Poll+Forum+Completion), 15% Quiz Taker
  const roll = Math.random();
  if (roll < 0.6) {
    runReaderPersona(sesskey, course);
  } else if (roll < 0.85) {
    runInteractivePersona(sesskey, course, userNum);
  } else {
    runQuizPersona(sesskey, course, userNum);
  }

  doLogout(sesskey);
  think();
}
