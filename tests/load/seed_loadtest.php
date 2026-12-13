<?php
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

/**
 * Production-safe Moodle 5.x load-test seeder (zero PHPUnit dependency).
 *
 * Uses Moodle's native runtime APIs (add_moduleinfo, forum_add_discussion,
 * question_bank, quiz_add_quiz_question) to populate existing courses created
 * by admin/tool/generator/cli/maketestcourse.php with N unique students plus
 * interactive read/write modules: Page (manual completion), Forum, Poll
 * (mod_choice, allowupdate=1), and a 5-question graded Quiz (mod_quiz).
 *
 * Environment variables:
 *   MOODLE_PATH        Moodle root directory (default: /moodleroot-instance1/moodle)
 *   RUN_BENCHMARK      Set to 1 to run report_benchmark
 *   BENCHMARK_ONLY     Set to 1 to exit immediately after report_benchmark
 *   LOADTEST_USERS     Number of unique student accounts (default: 2000)
 *   LOADTEST_PASSWORD  Password for seeded students (required unless BENCHMARK_ONLY=1)
 *   LOADTEST_COURSES   Comma-separated course shortnames (default: LOADTEST_1,LOADTEST_2,LOADTEST_3)
 */

define('CLI_SCRIPT', true);
define('BENCHSTART', microtime(true));
$moodlepath = getenv('MOODLE_PATH') ?: '/moodleroot-instance1/moodle';
require($moodlepath . '/config.php');
define('BENCHSTOP', microtime(true));

require_once($CFG->libdir . '/adminlib.php');
require_once($CFG->libdir . '/clilib.php');
require_once($CFG->libdir . '/completionlib.php');
require_once($CFG->libdir . '/questionlib.php');
require_once($CFG->dirroot . '/user/lib.php');
require_once($CFG->dirroot . '/course/lib.php');
require_once($CFG->dirroot . '/course/modlib.php');
require_once($CFG->dirroot . '/mod/forum/lib.php');
require_once($CFG->dirroot . '/mod/quiz/locallib.php');

\core\session\manager::set_user(get_admin());

if (getenv('RUN_BENCHMARK') === '1' && file_exists($CFG->dirroot . '/report/benchmark/locallib.php')) {
    require_once($CFG->dirroot . '/report/benchmark/locallib.php');
    require_once($CFG->dirroot . '/report/benchmark/testlib.php');
    $bench = new report_benchmark();
    echo "=== MOODLE_REPORT_BENCHMARK_START ===\n";
    $total = 0.0;
    foreach ($bench->get_results() as $r) {
        $d = (float)($r['during'] ?? 0);
        $total += $d;
        $label = $r['name'] ?? ('test_' . ($r['id'] ?? '?'));
        echo sprintf("#%-2s %-48s %.4fs (limit=%.2fs)\n", $r['id'], $label, $d, (float)($r['limit'] ?? 0));
    }
    echo sprintf("TOTAL_SECONDS=%.4f SCORE_POINTS=%d\n", $total, (int)round($total * 100));
    echo "=== MOODLE_REPORT_BENCHMARK_END ===\n";
}

if (getenv('BENCHMARK_ONLY') === '1') {
    exit(0);
}

$password = getenv('LOADTEST_PASSWORD');
if ($password === false || $password === '') {
    fwrite(STDERR, "ERROR: LOADTEST_PASSWORD environment variable must be set.\n");
    exit(1);
}

$numusers = (int)(getenv('LOADTEST_USERS') ?: 2000);
$shortnames = explode(',', getenv('LOADTEST_COURSES') ?: 'LOADTEST_1,LOADTEST_2,LOADTEST_3');

set_config('enablecompletion', 1);
set_config('noemailever', 1);
set_config('debug', 0);
set_config('debugdisplay', 0);

$courses = [];
foreach ($shortnames as $sn) {
    $sn = trim($sn);
    $course = $DB->get_record('course', ['shortname' => $sn], '*', MUST_EXIST);
    if ((int)$course->enablecompletion !== 1) {
        $DB->set_field('course', 'enablecompletion', 1, ['id' => $course->id]);
        $course->enablecompletion = 1;
    }
    $courses[] = $course;
}

// Precompute one bcrypt hash so bulk user seeding finishes in seconds while
// every live login still runs full password_verify() CPU verification.
$pwhash = hash_internal_user_password($password);
$now = time();
$existing = $DB->get_records_sql_menu(
    "SELECT username, id FROM {user} WHERE username LIKE 'loaduser_%' AND deleted = 0"
);
$toinsert = [];
for ($i = 1; $i <= $numusers; $i++) {
    $uname = sprintf('loaduser_%04d', $i);
    if (isset($existing[$uname])) {
        continue;
    }
    $u = new stdClass();
    $u->auth = 'manual';
    $u->confirmed = 1;
    $u->policyagreed = 1;
    $u->deleted = 0;
    $u->suspended = 0;
    $u->mnethostid = $CFG->mnet_localhost_id;
    $u->username = $uname;
    $u->password = $pwhash;
    $u->idnumber = $uname;
    $u->firstname = 'Load';
    $u->lastname = sprintf('Student %04d', $i);
    $u->email = $uname . '@example.invalid';
    $u->emailstop = 1;
    $u->autosubscribe = 0;
    $u->trackforums = 0;
    $u->maildisplay = 0;
    $u->lang = 'en';
    $u->timezone = '99';
    $u->timecreated = $now;
    $u->timemodified = $now;
    $toinsert[] = $u;
    if (count($toinsert) >= 500) {
        $DB->insert_records('user', $toinsert);
        $toinsert = [];
    }
}
if (!empty($toinsert)) {
    $DB->insert_records('user', $toinsert);
}
echo "Seeded/verified {$numusers} loaduser accounts.\n";

$allusers = $DB->get_records_sql_menu(
    "SELECT username, id FROM {user} WHERE username LIKE 'loaduser_%' AND deleted = 0 ORDER BY username ASC"
);
$studentrole = $DB->get_record('role', ['shortname' => 'student'], '*', MUST_EXIST);
$manual = enrol_get_plugin('manual');

$enrolinstances = [];
foreach ($courses as $idx => $course) {
    $inst = $DB->get_record('enrol', ['courseid' => $course->id, 'enrol' => 'manual'], '*');
    if (!$inst) {
        $enrolid = $manual->add_default_instance($course);
        $inst = $DB->get_record('enrol', ['id' => $enrolid], '*', MUST_EXIST);
    }
    $enrolinstances[$idx] = $inst;
}

$enrolcount = 0;
for ($i = 1; $i <= $numusers; $i++) {
    $uname = sprintf('loaduser_%04d', $i);
    $uid = (int)$allusers[$uname];
    $cidx = ($i - 1) % count($courses);
    $inst = $enrolinstances[$cidx];
    if (!$DB->record_exists('user_enrolments', ['enrolid' => $inst->id, 'userid' => $uid])) {
        $manual->enrol_user($inst, $uid, $studentrole->id, 0, 0, ENROL_USER_ACTIVE);
        $enrolcount++;
    }
}
echo "Enrolled {$enrolcount} new student enrolments across " . count($courses) . " courses.\n";

function create_native_module(stdClass $course, string $modulename, array $fields): stdClass {
    global $DB;
    $mod = $DB->get_record('modules', ['name' => $modulename], '*', MUST_EXIST);
    $info = new stdClass();
    $info->modulename = $modulename;
    $info->module = $mod->id;
    $info->course = $course->id;
    $info->section = 1;
    $info->visible = 1;
    $info->visibleoncoursepage = 1;
    $info->cmidnumber = '';
    $info->groupmode = 0;
    $info->groupingid = 0;
    $info->completion = COMPLETION_TRACKING_MANUAL;
    $info->completionexpected = 0;
    $info->showdescription = 0;
    foreach ($fields as $k => $v) {
        $info->$k = $v;
    }
    return add_moduleinfo($info, $course);
}

$manifestcourses = [];
foreach ($courses as $course) {
    $page = $DB->get_record('page', ['course' => $course->id, 'name' => 'Load Test Reading Page']);
    if (!$page) {
        $modinfo = create_native_module($course, 'page', [
            'name' => 'Load Test Reading Page',
            'introeditor' => [
                'text' => '<p>Structured reading module for concurrent load validation.</p>',
                'format' => FORMAT_HTML,
                'itemid' => 0,
            ],
            'page' => [
                'text' => str_repeat('<p>Moodle on Google Cloud load benchmark study material section.</p>', 12),
                'format' => FORMAT_HTML,
                'itemid' => 0,
            ],
            'display' => 5,
            'printintro' => 0,
            'printlastmodified' => 1,
        ]);
        $pagecmid = (int)$modinfo->coursemodule;
    } else {
        $cm = get_coursemodule_from_instance('page', $page->id, $course->id, false, MUST_EXIST);
        $pagecmid = (int)$cm->id;
    }

    $forum = $DB->get_record('forum', ['course' => $course->id, 'name' => 'Load Test Discussion Forum']);
    if (!$forum) {
        $modinfo = create_native_module($course, 'forum', [
            'name' => 'Load Test Discussion Forum',
            'type' => 'general',
            'introeditor' => [
                'text' => '<p>Active discussion forum for concurrent read and reply benchmarks.</p>',
                'format' => FORMAT_HTML,
                'itemid' => 0,
            ],
            'forcesubscribe' => FORUM_DISALLOWSUBSCRIBE,
            'trackingtype' => FORUM_TRACKING_OFF,
            'maxbytes' => 512000,
            'maxattachments' => 1,
            'assessed' => 0,
            'scale' => 0,
            'grade_forum' => 0,
            'duedate' => 0,
            'cutoffdate' => 0,
            'blockperiod' => 0,
            'blockafter' => 0,
            'warnafter' => 0,
            'rsstype' => 0,
            'rssarticles' => 0,
        ]);
        $forumcmid = (int)$modinfo->coursemodule;
        $forum = $DB->get_record('forum', ['id' => $modinfo->instance], '*', MUST_EXIST);
    } else {
        $cm = get_coursemodule_from_instance('forum', $forum->id, $course->id, false, MUST_EXIST);
        $forumcmid = (int)$cm->id;
    }
    $disc = $DB->get_record('forum_discussions', ['forum' => $forum->id], '*', IGNORE_MULTIPLE);
    if (!$disc) {
        $discussion = new stdClass();
        $discussion->course = $course->id;
        $discussion->forum = $forum->id;
        $discussion->name = 'Course Q&A Thread';
        $discussion->message = '<p>Share your feedback and answers to this topic.</p>';
        $discussion->messageformat = FORMAT_HTML;
        $discussion->messagetrust = 0;
        $discussion->mailnow = 0;
        $discussion->groupid = -1;
        $discussion->timestart = 0;
        $discussion->timeend = 0;
        $discussion->pinned = 0;
        $discid = forum_add_discussion($discussion);
        $disc = $DB->get_record('forum_discussions', ['id' => $discid], '*', MUST_EXIST);
    }
    $parentpostid = (int)$disc->firstpost;

    $choice = $DB->get_record('choice', ['course' => $course->id, 'name' => 'Load Test Live Poll']);
    if (!$choice) {
        $modinfo = create_native_module($course, 'choice', [
            'name' => 'Load Test Live Poll',
            'introeditor' => [
                'text' => '<p>Vote on your preferred study session format.</p>',
                'format' => FORMAT_HTML,
                'itemid' => 0,
            ],
            'display' => 0,
            'allowupdate' => 1,
            'allowmultiple' => 0,
            'limitanswers' => 0,
            'option' => ['Live Workshop', 'Self-Paced Lab', 'Peer Study Group', 'Office Hours Q&A'],
            'limit' => [0, 0, 0, 0],
            'optionid' => [0, 0, 0, 0],
            'showresults' => 3,
            'publish' => 0,
            'showunanswered' => 0,
            'includeinactive' => 0,
            'timeopen' => 0,
            'timeclose' => 0,
            'showpreview' => 0,
            'completionsubmit' => 0,
        ]);
        $choicecmid = (int)$modinfo->coursemodule;
        $choice = $DB->get_record('choice', ['id' => $modinfo->instance], '*', MUST_EXIST);
    } else {
        $cm = get_coursemodule_from_instance('choice', $choice->id, $course->id, false, MUST_EXIST);
        $choicecmid = (int)$cm->id;
    }
    $optionids = array_values(array_map('intval', $DB->get_fieldset_select(
        'choice_options',
        'id',
        'choiceid = ?',
        [$choice->id]
    )));

    $quiz = $DB->get_record('quiz', ['course' => $course->id, 'name' => 'Load Test Assessment Quiz']);
    if (!$quiz) {
        $modinfo = create_native_module($course, 'quiz', [
            'name' => 'Load Test Assessment Quiz',
            'introeditor' => [
                'text' => '<p>5-question graded assessment exercising Moodle question engine writes.</p>',
                'format' => FORMAT_HTML,
                'itemid' => 0,
            ],
            'timeopen' => 0,
            'timeclose' => 0,
            'timelimit' => 0,
            'overduehandling' => 'autosubmit',
            'graceperiod' => 0,
            'attempts' => 0,
            'grademethod' => 1,
            'questionsperpage' => 5,
            'navmethod' => 'free',
            'shuffleanswers' => 0,
            'preferredbehaviour' => 'deferredfeedback',
            'canredoquestions' => 0,
            'attemptonlast' => 0,
            'attemptduring' => 1,
            'correctnessduring' => 1,
            'maxmarksduring' => 1,
            'marksduring' => 1,
            'specificfeedbackduring' => 1,
            'generalfeedbackduring' => 1,
            'rightanswerduring' => 1,
            'overallfeedbackduring' => 1,
            'attemptimmediately' => 1,
            'correctnessimmediately' => 1,
            'maxmarksimmediately' => 1,
            'marksimmediately' => 1,
            'specificfeedbackimmediately' => 1,
            'generalfeedbackimmediately' => 1,
            'rightanswerimmediately' => 1,
            'overallfeedbackimmediately' => 1,
            'attemptopen' => 1,
            'correctnessopen' => 1,
            'maxmarksopen' => 1,
            'marksopen' => 1,
            'specificfeedbackopen' => 1,
            'generalfeedbackopen' => 1,
            'rightansweropen' => 1,
            'overallfeedbackopen' => 1,
            'attemptclosed' => 1,
            'correctnessclosed' => 1,
            'maxmarksclosed' => 1,
            'marksclosed' => 1,
            'specificfeedbackclosed' => 1,
            'generalfeedbackclosed' => 1,
            'rightanswerclosed' => 1,
            'overallfeedbackclosed' => 1,
            'showuserpicture' => 0,
            'decimalpoints' => 2,
            'questiondecimalpoints' => -1,
            'showblocks' => 0,
            'quizpassword' => '',
            'subnet' => '',
            'delay1' => 0,
            'delay2' => 0,
            'browsersecurity' => '-',
            'grade' => 10,
            'feedbacktext' => [['text' => '', 'format' => FORMAT_HTML]],
            'feedbackboundaries' => [],
            'boundary_repeats' => 0,
        ]);
        $quizcmid = (int)$modinfo->coursemodule;
        $quiz = $DB->get_record('quiz', ['id' => $modinfo->instance], '*', MUST_EXIST);
    } else {
        $cm = get_coursemodule_from_instance('quiz', $quiz->id, $course->id, false, MUST_EXIST);
        $quizcmid = (int)$cm->id;
    }

    // Ensure 5 multiple-choice questions exist in the quiz module context (idempotent).
    $slots = $DB->count_records('quiz_slots', ['quizid' => $quiz->id]);
    if ($slots < 5) {
        $quizctx = context_module::instance($quizcmid);
        $cat = question_make_default_categories([$quizctx]);
        $qtype = question_bank::get_qtype('multichoice');

        for ($qnum = $slots + 1; $qnum <= 5; $qnum++) {
            $q = new stdClass();
            $q->qtype = 'multichoice';
            $q->category = $cat->id;
            $q->contextid = $quizctx->id;

            $fromform = new stdClass();
            $fromform->category = $cat->id . ',' . $quizctx->id;
            $fromform->name = "LoadTest {$course->shortname} Q{$qnum}";
            $fromform->questiontext = [
                'text' => "<p>Question {$qnum}: Select the correct option.</p>",
                'format' => FORMAT_HTML,
            ];
            $fromform->generalfeedback = ['text' => '', 'format' => FORMAT_HTML];
            $fromform->defaultmark = 1.0;
            $fromform->penalty = 0.3333333;
            $fromform->single = 1;
            $fromform->shuffleanswers = 0;
            $fromform->answernumbering = 'abc';
            $fromform->showstandardinstruction = 0;
            $fromform->correctfeedback = ['text' => 'Correct.', 'format' => FORMAT_HTML];
            $fromform->partiallycorrectfeedback = ['text' => 'Partially correct.', 'format' => FORMAT_HTML];
            $fromform->incorrectfeedback = ['text' => 'Incorrect.', 'format' => FORMAT_HTML];
            $fromform->shownumcorrect = 0;
            $fromform->answer = [
                ['text' => 'Option A (Correct)', 'format' => FORMAT_HTML],
                ['text' => 'Option B', 'format' => FORMAT_HTML],
                ['text' => 'Option C', 'format' => FORMAT_HTML],
                ['text' => 'Option D', 'format' => FORMAT_HTML],
            ];
            $fromform->fraction = ['1.0', '0.0', '0.0', '0.0'];
            $fromform->feedback = [
                ['text' => '', 'format' => FORMAT_HTML],
                ['text' => '', 'format' => FORMAT_HTML],
                ['text' => '', 'format' => FORMAT_HTML],
                ['text' => '', 'format' => FORMAT_HTML],
            ];
            $fromform->status = \core_question\local\bank\question_version_status::QUESTION_STATUS_READY;

            $saved = $qtype->save_question($q, $fromform);
            quiz_add_quiz_question($saved->id, $quiz, 1, 1.0);
        }
        $quizobj = \mod_quiz\quiz_settings::create($quiz->id);
        $quizobj->get_grade_calculator()->recompute_quiz_sumgrades();
    }

    rebuild_course_cache($course->id, true);

    $manifestcourses[] = [
        'shortname' => $course->shortname,
        'course_id' => (int)$course->id,
        'page_cmid' => $pagecmid,
        'forum_id' => (int)$forum->id,
        'forum_cmid' => $forumcmid,
        'discussion_id' => (int)$disc->id,
        'parent_post_id' => $parentpostid,
        'choice_id' => (int)$choice->id,
        'choice_cmid' => $choicecmid,
        'choice_option_ids' => $optionids,
        'quiz_id' => (int)$quiz->id,
        'quiz_cmid' => $quizcmid,
    ];
}

$themejs = '/lib/javascript.php/' . (int)$CFG->jsrev . '/lib/javascript-static.js';
purge_all_caches();

// Intentionally omit user_password from the emitted manifest; pass USER_PASSWORD
// to Cloud Run Jobs via Secret Manager or runtime environment variables.
$manifest = [
    'site_url' => $CFG->wwwroot,
    'moodle_release' => $CFG->release,
    'user_prefix' => 'loaduser_',
    'user_count' => $numusers,
    'static_asset_path' => $themejs,
    'courses' => $manifestcourses,
    'baseline_counts' => [
        'users' => (int)$DB->count_records('user', ['deleted' => 0]),
        'choice_answers' => (int)$DB->count_records('choice_answers'),
        'forum_posts' => (int)$DB->count_records('forum_posts'),
        'quiz_attempts' => (int)$DB->count_records('quiz_attempts'),
        'completions' => (int)$DB->count_records('course_modules_completion'),
    ],
];

echo "---MANIFEST_START---\n";
echo json_encode($manifest, JSON_PRETTY_PRINT | JSON_UNESCAPED_SLASHES) . "\n";
echo "---MANIFEST_END---\n";
