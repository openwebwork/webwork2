package WeBWorK::ContentGenerator::Instructor::ProblemSetDetail;
use Mojo::Base 'WeBWorK::ContentGenerator', -signatures;

=head1 NAME

WeBWorK::ContentGenerator::Instructor::ProblemSetDetail - Edit general set and
specific user/set information as well as problem information

=cut

use Exporter qw(import);
use Mojo::File;

use WeBWorK::Utils             qw(cryptPassword x);
use WeBWorK::Utils::Files      qw(surePathToFile);
use WeBWorK::Utils::Instructor qw(assignProblemsToAllSetUsers addProblemToSet);
use WeBWorK::Utils::JITAR      qw(seq_to_jitar_id jitar_id_to_seq);
use WeBWorK::Utils::Sets       qw(format_set_name_display);
use WeBWorK::ExternalProblem   qw(isExternalSource);
require WeBWorK::PG;

our @EXPORT_OK = qw(FIELD_PROPERTIES);

# These constants determine which fields belong to what type of record.
use constant SET_FIELDS => [
	qw(set_header hardcopy_header open_date reduced_scoring_date due_date answer_date visible description
		enable_reduced_scoring  restricted_release restricted_status restrict_ip relax_restrict_ip
		assignment_type use_grade_auth_proctor attempts_per_version version_time_limit time_limit_cap
		versions_per_interval time_interval problem_randorder problems_per_page
		hide_score:hide_score_by_problem hide_work hide_hint restrict_prob_progression email_instructor)
];
use constant PROBLEM_FIELDS =>
	[qw(source_file value max_attempts showMeAnother showHintsAfter prPeriod att_to_open_children counts_parent_grade)];
use constant USER_PROBLEM_FIELDS => [qw(problem_seed status)];

# These constants determine what order those fields should be displayed in.
# Currently the code assumes the ordered set of gateway problem fields is a
# subset of the default problem fields, is a subset of the jitar problem
# fields. If this relationship changes, update the logic in fieldTable too.
use constant HEADER_ORDER        => [qw(set_header hardcopy_header)];
use constant PROBLEM_FIELD_ORDER => [qw(problem_seed status value max_attempts showMeAnother showHintsAfter prPeriod)];
use constant GATEWAY_PROBLEM_FIELD_ORDER => [qw(problem_seed status value)];
use constant JITAR_PROBLEM_FIELD_ORDER => [
	qw(problem_seed status value max_attempts showMeAnother showHintsAfter prPeriod att_to_open_children
		counts_parent_grade)
];

# Exclude the gateway set fields from the set field order, because they are only displayed for sets that are gateways.
# This results in a bit of convoluted logic below, but it saves burdening people who are only using homework assignments
# with all of the gateway parameters.
# FIXME: In the long run, we may want to let hide_score and hide_work be set for non-gateway assignments.  Currently
# they are only used for gateways.
use constant SET_FIELD_ORDER => [
	qw(open_date reduced_scoring_date due_date answer_date visible enable_reduced_scoring restricted_release
		restricted_status restrict_ip relax_restrict_ip hide_hint assignment_type)
];
use constant GATEWAY_SET_FIELD_ORDER => [
	qw(version_time_limit time_limit_cap attempts_per_version time_interval versions_per_interval problem_randorder
		problems_per_page hide_score:hide_score_by_problem hide_work)
];
use constant JITAR_SET_FIELD_ORDER => [qw(restrict_prob_progression email_instructor)];

# This constant is a massive hash of information corresponding to each db field.
# This hash should make it possible to NEVER have explicitly: if (somefield) { blah() }
#
# All but name are optional
#   some_field => {
#     name      => "Some Field",
#     type      => "edit",          # edit, choose, hidden, view, [min, max, step] - defines how the data is displayed
#                                     [min, max, step] will introduce validation, so should not be used on just any
#                                     input where we expect numbers
#     size      => "50",            # size of the edit box (if any)
#     override  => "all",           # none, one, any, all - defines for whom this data can be overridden
#     module    => "problem_list",  # WeBWorK module
#     default   => 0                # if a field cannot default to undefined/empty what should it default to
#     labels    => {                # Display labels for type "choose" or type "[min, max, step]".
#       1 => x('Yes'),              # This is required for type "choose", is optional for type "[min, max, step]",
#       0 => x('No'),               # and should never be used for any other type.
#     },
#     choices   => [ qw(0 1) ]      # Order of the labels above. This must be given if labels is.
#     convertby => 60,              # divide incoming database field values by this, and multiply when saving
#
# Note that if "type" is "[min, max, step]" and "labels" is defined, then a select will be shown before the numeric
# input with the labels as options.  The label values must not overlap with the numeric values (i.e., min must be
# greater than all defined label values), and must be numeric. The labels must also include a "numeric" label.  This
# label will be shown when the number input value is used. It is important that the choices should not include the
# special "numeric" value, and that all other choices have numeric values.

# FIXME: The override "none" case needs to be revisited if it is ever used again.  It is definitely not implemented
# correctly, or it is pointless. If override "none" is to mean it can't be changed at all, then why have it? But then
# again, with the current implementation fields set to override "none" are not shown when editing for more than one
# user, but are shown when editing for one user (although they still can't be edited).  That doesn't make sense.  The
# previous fields that used it were also of type "hidden", and it turns out that type "hidden" and override "none"
# really means don't use at all, and so listing them was pointless.

use constant BLANKPROBLEM => 'newProblem.pg';

# Use the x function to mark strings for localization.
use constant FIELD_PROPERTIES => {
	# Set information
	set_header => {
		name     => x('Set Header'),
		type     => 'edit',
		size     => '50',
		override => 'all',
		module   => 'problem_list',
		default  => '',
	},
	hardcopy_header => {
		name     => x('Hardcopy Header'),
		type     => 'edit',
		size     => '50',
		override => 'all',
		module   => 'hardcopy_preselect_set',
		default  => '',
	},
	description => {
		name     => x('Description'),
		type     => 'edit',
		override => 'all',
		default  => '',
	},
	open_date => {
		name      => x('Open Date'),
		type      => 'edit',
		size      => '25',
		override  => 'any',
		help_text => x(
			'This is generally the date when students can begin visiting the set and submitting answers. '
				. 'Prior to this date, if the set is assigned to a user and it is flagged "visible", '
				. 'they can see that it exists and when it will open, but cannot view the problems. '
				. 'If using "course" grade passback to an LMS, only those sets that are past their open date '
				. 'are factored in to the overall course grade that is passed back.  Note that certain '
				. 'permissions can be changed so that the details explained here are no longer true.'
		)
	},
	due_date => {
		name      => x('Close Date'),
		type      => 'edit',
		size      => '25',
		override  => 'any',
		help_text => x(
			'This is generally the date when students can no longer use the "Submit" button to submit an answer and '
				. 'have it assessed for credit.  However students can still visit the set, type or select answers, '
				. 'and use the "Check Answers" button to be assessed without credit.  Note that certain permissions '
				. 'can be changed so that the details explained here are no longer true. This date must come on or '
				. 'after the open date.'
		)
	},
	answer_date => {
		name      => x('Answers Available Date'),
		type      => 'edit',
		size      => '25',
		override  => 'any',
		help_text => x(
			'This is generally the date when students can click a checkbox to see the expected correct answers '
				. 'to problems in the set.  If a problem has a coded solution, this is also when thy can click '
				. 'to see that solution.  Note that certain permissions can be changed so that the details '
				. 'explained here are no longer true.  This date must come on or after the close date.'
		)
	},
	visible => {
		name     => x('Visible to Students'),
		type     => 'choose',
		override => 'all',
		choices  => [qw(0 1)],
		labels   => {
			1 => x('Yes'),
			0 => x('No'),
		},
		help_text =>
			x('Use this to hide the existence of this set from students, even when it is assigned to them.'),
	},
	enable_reduced_scoring => {
		name     => x('Reduced Scoring Enabled'),
		type     => 'choose',
		override => 'any',
		choices  => [qw(0 1)],
		labels   => {
			1 => x('Yes'),
			0 => x('No'),
		},
		help_text => x('See "Reduced Scoring Date".'),
	},
	reduced_scoring_date => {
		name      => x('Reduced Scoring Date'),
		type      => 'edit',
		size      => '25',
		override  => 'any',
		help_text => x(
			'This date should be on or after the open date, and earlier or equal to the close date. '
				. 'Answers submitted between the reduced scoring date and the close date are scaled down '
				. 'by a factor that you can set in the Course Config page.  If reduced scoring is being '
				. 'used, note that students will consider the reduced scoring date to be the "due date", '
				. 'since that is the date when they can no longer earn 100% for problems.'
		)
	},
	restricted_release => {
		name      => x('Restrict Release by Set(s)'),
		type      => 'edit',
		size      => '30',
		override  => 'any',
		help_text => x(
			'This set will be unavailable to students until they have earned the "Score Required for Release" on the '
				. 'sets selected in this field.  Hold down Ctrl (or Cmd on Mac) to select or deselect multiple sets.'
		)
	},
	restricted_status => {
		name     => x('Score Required for Release'),
		type     => 'choose',
		override => 'any',
		choices  => [qw(1 0.9 0.8 0.7 0.6 0.5 0.4 0.3 0.2 0.1)],
		labels   => {
			'0.1' => '10%',
			'0.2' => '20%',
			'0.3' => '30%',
			'0.4' => '40%',
			'0.5' => '50%',
			'0.6' => '60%',
			'0.7' => '70%',
			'0.8' => '80%',
			'0.9' => '90%',
			'1'   => '100%',
		},
		help_text => x('See "Restrict Release by Set(s)".'),
	},
	restrict_ip => {
		name     => x('Restrict Access by Location'),
		type     => 'choose',
		override => 'any',
		choices  => [qw(No RestrictTo DenyFrom)],
		labels   => {
			No         => x('No'),
			RestrictTo => x('Restrict To'),
			DenyFrom   => x('Deny From'),
		},
		default   => 'No',
		help_text => x(
			'You may choose to restrict student access to this set to specified locations.  Alternatively, you may '
				. 'choose to block access from specified locations.  Locations are defined by the WeBWorK '
				. 'administrator by IP address or address range.  The list of defined locations will appear after '
				. 'saving this option with "Restrict To" or "Deny From".'
		)
	},
	relax_restrict_ip => {
		name     => x('Relax Location Restrictions'),
		type     => 'choose',
		override => 'any',
		choices  => [qw(No AfterAnswerDate AfterVersionAnswerDate)],
		labels   => {
			No                     => x('Never'),
			AfterAnswerDate        => x('After Answer Date'),
			AfterVersionAnswerDate => x('After Test Version Answer Date'),
		},
		default   => 'No',
		help_text => x(
			'When location restrictions are applied (see "Restrict Access by Location") you may choose to relax those '
				. 'restrictions after the answer date.  In the case of a test, the set\'s answer date and the date of '
				. 'an individual version may differ, and you can choose which answer date to use.  For a set that is '
				. 'not a test, both options are interpreted as the regular set answer date.'
		)
	},
	assignment_type => {
		name     => x('Assignment Type'),
		type     => 'choose',
		override => 'all',
		choices  => [qw(default gateway proctored_gateway jitar)],
		labels   => {
			default           => x('Homework'),
			gateway           => x('Test'),
			proctored_gateway => x('Proctored Test'),
			jitar             => x('Just in Time Assessment and Review')
		},
		help_text => x(
			'With "Homework", students visit each problem one at a time.  They submit answers for one problem at a '
				. 'time and immediately receive feedback.  With "Test", students will submit all answers for all '
				. 'problems at once.  They may or may not receive feedback right away depending upon other '
				. 'settings.  Also a "Test" can have a time limit, where the student needs to start between the '
				. 'open date and the close date, but once started has only so much time.  Also a "Test" can '
				. 'be configured to allow taking new, re-randomized versions.  A "Proctored Test" is the same as '
				. 'a "Test", but in order to begin, either a classwide password specific to this set is needed, '
				. 'or a higher level user must enter their username and password on the student\'s screen. '
				. 'A "Just in Time Assessment and Review" set is like a "Homework" set, but can be configured '
				. 'to introduce more exercises when a student answers a given exercise incorrectly so many times.'
		)
	},
	version_time_limit => {
		name      => x('Test Time Limit'),
		type      => 'edit',
		size      => '4',
		override  => 'any',
		default   => '0',
		convertby => 60,
		help_text => x(
			'This sets a number of minutes for each version of a test, once it is started.  Use "0" to indicate no '
				. 'time limit.  If there is a time limit, then there will be an indication that this is a timed '
				. 'test on the main "Assignments" page.  Additionally the student will be sent to a confirmation '
				. 'page before they can begin. Note that the actual time a student will have to complete a timed test '
				. 'is the product of this time limit and the accommodation time factor set for the student in the '
				. 'accounts manager.'
		)
	},
	time_limit_cap => {
		name     => x('Cap Test Time at Close Date'),
		type     => 'choose',
		override => 'all',
		choices  => [qw(0 1)],
		labels   => {
			'0' => x('No'),
			'1' => x('Yes')
		},
		help_text => x(
			'A student might start a timed test close to the close date.  This setting allows to either cut them off '
				. 'at the close date or allow them the full time limit.'
		)
	},
	attempts_per_version => {
		name      => x("Graded Submissions per Version"),
		type      => [ 0, undef, 1 ],
		size      => '3',
		override  => 'any',
		default   => '0',
		help_text => x(
			'A test may be configured to allow students one or more versions.  For each version, this is the number of '
				. 'times you will allow them to click to have that version graded.  Depending on other settings, '
				. 'they may or may not be able to see scores and feedback following each grading. '
				. 'Use "0" to indicate there is no cap on the number of graded submissions.'
		)
	},
	time_interval => {
		name      => x('Time Interval for New Versions'),
		type      => 'edit',
		size      => '5',
		override  => 'any',
		default   => '0',
		convertby => 60,
		help_text => x(
			'You may set a time interval in minutes.  Within this time interval, students may start new randomized '
				. 'versions of the test.  However they may only start as many new versions as you set for "Versions '
				. 'per Interval".  When the time interval ends, the cap is reset.  This feature is intended to allow '
				. 'students an immediate retake, but require them to take a break (and perhaps study more) after too '
				. 'many low scoring attempts in close succession.  Use "0" to indicate an infinite time interval, '
				. 'which is what you want for an absolute cap on the number of new versions overall.'
		)
	},
	versions_per_interval => {
		name      => x('Versions per Interval'),
		type      => [ 0, undef, 1 ],
		size      => '3',
		override  => 'any',
		default   => '0',
		format    => '[0-9]+',                                     # an integer, possibly zero
		help_text => x('See "Time Interval for New Versions".'),
	},
	problem_randorder => {
		name     => x('Order Problems Randomly'),
		type     => 'choose',
		choices  => [qw(0 1)],
		override => 'any',
		labels   => {
			0 => x('No'),
			1 => x('Yes')
		},
		help_text => x(
			'Order problems randomly or not.  If you will be manually reviewing student answers, you might not want to '
				. 'order problems randomly to facilitate assembly line grading.'
		)
	},
	problems_per_page => {
		name      => x('Problems per Page'),
		type      => [ 0, undef, 1 ],
		size      => '3',
		override  => 'any',
		default   => '1',
		help_text => x(
			'A test is broken up into pages with this many problems on each page.  Students can move from page to page '
				. 'without clicking to grade the test, and their temporary answers will be saved.  Use "0" to indicate '
				. '"all problems on one page".  For tests with many problems, either extreme (1 per page or "all on '
				. 'one page") has drawbacks.  With 1 per page, the student has many pages and may be frustrated trying '
				. 'to go back and find a particular problem.  With "all on one page", the student may spend a lot of '
				. 'time on that one page without clicking anything that lets WeBWorK know they are still active, and '
				. 'their session might expire for inactivity before they get around to clicking the grade button. '
				. 'This situation can lead to their typed answers being lost and unrecoverable.  Additionally, having '
				. 'many problems load at the same time on one page can put a strain on the server.  This is especially '
				. 'worth considering if the test has many dynamically generated images, which can slow things down '
				. 'significantly.'
		)
	},
	'hide_score:hide_score_by_problem' => {
		name     => x('Show Scores on Finished Versions'),
		type     => 'choose',
		choices  => [qw(N:N Y:Y BeforeAnswerDate:N N:Y BeforeAnswerDate:Y)],
		override => 'any',
		labels   => {
			'N:N'                => x('Yes'),
			'Y:Y'                => x('No'),
			'BeforeAnswerDate:N' => x('Only after set answer date'),
			'N:Y'                => x('Totals only (not problem scores)'),
			'BeforeAnswerDate:Y' => x('Totals only, only after answer date')
		},
		default   => 'N:N',
		help_text => x(
			'After a test version either has no more allowed graded submissions or has its time limit expired, you may '
				. 'configure whether or not to allow students to see their scores on that version.'
		)
	},
	hide_work => {
		name     => x('Show Problems on Finished Versions'),
		type     => 'choose',
		choices  => [qw(N Y BeforeAnswerDate)],
		override => 'any',
		labels   => {
			'N'                => x('Yes'),
			'Y'                => x('No'),
			'BeforeAnswerDate' => x('Only after set answer date')
		},
		default   => 'N',
		help_text => x(
			'After a test version either has no more allowed graded submissions or has its time limit expired, you may '
				. 'configure whether or not to allow students to see the questions and the responses they gave.'
		)
	},
	use_grade_auth_proctor => {
		name     => x('Proctor Authorization Type'),
		type     => 'choose',
		override => 'any',
		choices  => [qw(Yes No)],
		labels   => {
			Yes => x('Both Start and Grade'),
			No  => x('Only Start')
		},
		default   => 'Yes',
		help_text => x(
			'Proctored tests always require authorization to start the test. "Both Start and Grade" will require '
				. 'either login proctor authorization or a password specific to this set to start the test, '
				. 'and grade proctor authorization to grade the test. "Only Start" requires either grade proctor '
				. 'authorization or a password specific to this set to start and no authorization to grade.'
		),
	},
	restrict_prob_progression => {
		name     => x('Restrict Problem Progression'),
		type     => 'choose',
		choices  => [qw(0 1)],
		override => 'all',
		default  => '0',
		labels   => {
			'1' => x('Yes'),
			'0' => x('No'),
		},
		help_text => x(
			'If this is enabled then students will be unable to attempt a problem until they have '
				. 'completed all of the previous problems and their child problems if necessary.'
		),
	},
	email_instructor => {
		name     => x('Email Instructor On Failed Attempt'),
		type     => 'choose',
		choices  => [qw(0 1)],
		override => 'any',
		default  => '0',
		labels   => {
			'1' => x('Yes'),
			'0' => x('No')
		},
		help_text => x(
			'If this is enabled then instructors with the ability to receive feedback emails will be '
				. 'notified whenever a student runs out of attempts on a problem and its children '
				. 'without receiving an adjusted status of 100%.'
		),
	},

	# In addition to the set fields above, there are a number of things
	# that are set but aren't in this table:
	#    any set proctor information (which is in the user tables), and
	#    any set location restriction information (which is in the
	#    location tables)

	# Problem information
	source_file => {
		name     => x('Source'),
		type     => 'edit',
		size     => 50,
		override => 'any',
		default  => '',
	},
	value => {
		name      => x('Weight'),
		type      => 'edit',
		size      => 6,
		override  => 'any',
		default   => '1',
		help_text => x(
			'This is a relative weight to be attached to the problem, either in the context of scoring the set, '
				. 'or in the context of calculating a score for a collection of sets.'
		)
	},
	max_attempts => {
		name      => x('Max Attempts'),
		type      => [ 0, undef, 1 ],
		size      => 6,
		override  => 'any',
		default   => '-1',
		choices   => [qw(-1)],
		labels    => { '-1' => x('Unlimited'), numeric => x('Limit to') },
		help_text => x(
			'You may cap the number of attempts a student can use for the problem. '
				. 'Select "Unlimited" to allow an unlimited number of attempts.'
		)
	},
	showMeAnother => {
		name      => x('Show Me Another'),
		type      => [ 0, undef, 1 ],
		size      => '6',
		override  => 'any',
		default   => '-2',
		choices   => [qw(-2 -1)],
		labels    => { '-2' => x('Course Default'), '-1' => x('Never'), numeric => x('After number of attempts is') },
		help_text => x(
			'When a student has more attempts than is specified here they will be able to view another '
				. 'version of this problem.  The "Show Me Another" feature is is disabled if "Never" is selected.'
		)
	},
	showHintsAfter => {
		name      => x('Show Hints'),
		type      => [ 0, undef, 1 ],
		size      => '6',
		override  => 'any',
		default   => '-2',
		choices   => [qw(-2 -1)],
		labels    => { '-2' => x('Course Default'), '-1' => x('Never'), numeric => x('After number of attempts is') },
		help_text => x(
			'This specifies the number of attempts before hints are shown to students. '
				. 'If "Never" is selected, then hints are disabled. '
				. 'Note that this will only have an effect if the problem has a hint.'
		),
	},
	prPeriod => {
		name      => x('Rerandomize'),
		type      => [ 1, undef, 1 ],
		size      => '6',
		override  => 'any',
		default   => '-1',
		choices   => [qw(-1 0)],
		labels    => { '-1' => x('Course Default'), '0' => x('Never'), numeric => x('After number of attempts is') },
		help_text => x(
			'This specifies the rerandomization period: the number of attempts before a new version of '
				. 'the problem is generated by changing the Seed value. '
				. 'Randomization is disabled if "Never" is selected.'
		),
	},
	problem_seed => {
		name      => x('Seed'),
		type      => [ 0, undef, 1 ],
		size      => 6,
		override  => 'one',
		help_text => x(
			'This number is used to control how the random elements of the problem will be generated. '
				. 'Change this number to rerandomize a student\'s version.'
		)
	},
	status => {
		name      => x('Status'),
		type      => 'edit',
		size      => 6,
		override  => 'one',
		default   => '0',
		help_text => x(
			'This is a number between 0 and 1 indicating the student\'s score for the problem.  Change this '
				. 'to 1 to manually award full credit on this problem.'
		)
	},
	hide_hint => {
		name     => x('Hide Hints from Students'),
		type     => 'choose',
		override => 'all',
		choices  => [qw(0 1)],
		labels   => {
			1 => x('Yes'),
			0 => x('No'),
		},
		help_text => x(
			'Problem files may have hints included in their code.  Use this option to suppress showing students these '
				. 'hints. Note that even if hints are not suppressed, there is a threshold number of attempts '
				. 'that a student must make before they have the option to view a hint.'
		)
	},
	att_to_open_children => {
		name      => x('Attempt Threshold for Children'),
		type      => [ 0, undef, 1 ],
		size      => 6,
		override  => 'any',
		default   => '0',
		choices   => [qw(-1)],
		labels    => { '-1' => x('No Attempts Remaining'), numeric => x('Number incorrect is') },
		help_text => x(
			'The child problems for this problem will become visible to the student when they either have more '
				. 'incorrect attempts than is specified here, or when they run out of attempts, whichever comes '
				. 'first.  Select "No Attempts Remaining" to indicate that child problems should only be available '
				. 'after a student runs out of attempts.'
		),
	},
	counts_parent_grade => {
		name     => x('Counts for Parent'),
		type     => 'choose',
		choices  => [qw(0 1)],
		override => 'any',
		default  => '0',
		labels   => {
			'1' => x('Yes'),
			'0' => x('No'),
		},
		help_text => x(
			'If this flag is set then this problem will count toward the grade of its parent problem.  In '
				. 'general the adjusted status on a problem is the larger of the problem\'s status and the weighted '
				. 'average of the status of its child problems which have this flag enabled.'
		),
	},
};

# Create a table of fields for the given parameters, one row for each db field.
# If only the setID is included, it creates a table of set information.
# If the problemID is included, it creates a table of problem information.
sub fieldTable ($c, $userID, $setID, $problemID, $globalRecord, $userRecord = undef, $setType = undef) {
	my $ce          = $c->ce;
	my @editForUser = $c->param('editForUser');
	my $forUsers    = scalar(@editForUser);
	my $forOneUser  = $forUsers == 1;
	my $isGWset     = defined $setType && $setType =~ /gateway/;
	my $isJitarSet  = defined $setType && $setType =~ /jitar/;

	# Needed for gateway/jitar output
	my $testFields  = '';
	my $jitarFields = '';

	# Are we editing a set version?
	my $setVersion = defined($userRecord) && $userRecord->version_id;

	# Needed for ip restrictions
	my $ipFields     = '';
	my $numLocations = 0;

	# Needed for set-level proctor
	my $proctorFields = '';

	my @fieldOrder;
	my %gwProblemFields;
	my %defaultProblemFields;
	if (defined $problemID) {
		%gwProblemFields      = map { $_ => 1 } @{ GATEWAY_PROBLEM_FIELD_ORDER() };
		%defaultProblemFields = map { $_ => 1 } @{ PROBLEM_FIELD_ORDER() };
		# Only show the additional jitar problem fields for jitar sets.
		# The default problem fields also includes the gateway problem fields.
		@fieldOrder = @{ $isJitarSet ? JITAR_PROBLEM_FIELD_ORDER() : PROBLEM_FIELD_ORDER() };
	} else {
		@fieldOrder = @{ SET_FIELD_ORDER() };

		($testFields, $jitarFields, $ipFields, $numLocations, $proctorFields) =
			$c->extraSetFields($userID, $setID, $globalRecord, $userRecord, $forUsers);
	}

	my $rows = $c->c;

	if ($forUsers) {
		push(
			@$rows,
			$c->tag(
				'tr',
				$problemID ? () : (class => 'table-primary'),
				$c->c(
					$c->tag(
						'th',
						class   => 'p-2',
						scope   => 'colgroup',
						colspan => 2,
						$problemID ? '' : $c->maketext('General Parameters')
					),
					$c->tag('th', class => 'p-2',             scope => 'col', $c->maketext('User Overrides')),
					$c->tag('th', class => 'p-2 text-nowrap', scope => 'col', $c->maketext('Set Values'))
				)->join('')
			)
		);
	} elsif (!$problemID) {
		push(
			@$rows,
			$c->tag(
				'tr',
				class => 'table-primary',
				$c->tag(
					'th',
					class   => 'p-2',
					scope   => 'colgroup',
					colspan => 3,
					$c->maketext('General Parameters')
				)
			)
		);
	}

	for my $field (@fieldOrder) {
		my $extraClass = '';

		if (defined $problemID) {
			# Skip any problem fields that are not shown when editing a user's test.
			next if $forUsers && $isGWset && !$gwProblemFields{$field};

			# Determine what class to apply to the table row. Note that gateway problem
			# fields are always shown, which is a subset of default problem fields which
			# is a subset of jitar problem fields. Jitar only fields are ignored because
			# they are only included for jitar sets and there is separate JavaScript logic
			# to show/hide them based on problem nesting.
			if ($forUsers || $gwProblemFields{$field}) {
				# These are always shown or we are editing a user set.
			} elsif ($defaultProblemFields{$field}) {
				$extraClass = 'default-problem-row' . ($isGWset ? ' d-none' : '');
			}
		}

		my %properties = %{ FIELD_PROPERTIES()->{$field} };

		# Don't show fields if that option isn't enabled.
		if (!$ce->{options}{enableConditionalRelease}
			&& ($field eq 'restricted_release' || $field eq 'restricted_status'))
		{
			$properties{'type'} = 'hidden';
		}

		if (!$ce->{pg}{ansEvalDefaults}{enableReducedScoring}
			&& ($field eq 'reduced_scoring_date' || $field eq 'enable_reduced_scoring'))
		{
			$properties{'type'} = 'hidden';
		} elsif ($ce->{pg}{ansEvalDefaults}{enableReducedScoring}
			&& $field eq 'reduced_scoring_date'
			&& !$globalRecord->reduced_scoring_date)
		{
			$globalRecord->reduced_scoring_date(
				$globalRecord->due_date - 60 * $ce->{pg}{ansEvalDefaults}{reducedScoringPeriod});
		}

		# We don't show the ip restriction option if there are
		# no defined locations, nor the relax_restrict_ip option
		# if we're not restricting ip access.
		next if ($field eq 'restrict_ip' && (!$numLocations || $setVersion));
		next
			if (
				$field eq 'relax_restrict_ip'
				&& (!$numLocations
					|| $setVersion
					|| ($forUsers  && $userRecord->restrict_ip eq 'No')
					|| (!$forUsers && ($globalRecord->restrict_ip eq '' || $globalRecord->restrict_ip eq 'No')))
			);

		# Skip the problem seed if we are not editing for one user, or if we are editing a gateway set for users,
		# but aren't editing a set version.
		next if ($field eq 'problem_seed' && (!$forOneUser || ($isGWset && $forUsers && !$setVersion)));

		# Skip the status if we are not editing for one user.
		next if ($field eq 'status' && !$forOneUser);

		# Skip the Show Me Another value if SMA is not enabled.
		next if ($field eq 'showMeAnother' && !$ce->{pg}{options}{enableShowMeAnother});

		# Skip the periodic re-randomization field if it is not enabled.
		next if ($field eq 'prPeriod' && !$ce->{pg}{options}{enablePeriodicRandomization});

		unless ($properties{type} eq 'hidden') {
			my @row = $c->fieldHTML($userID, $setID, $problemID, $globalRecord, $userRecord, $field);
			push(
				@$rows,
				$c->tag(
					'tr',
					$extraClass ? (class => $extraClass) : (),
					$c->c(map { $c->tag('td', $_) } @row)->join('')
				)
			) if @row > 1;
		}

		# Finally, put in extra fields that are exceptions to the usual display mechanism.
		push(@$rows, $ipFields) if $field eq 'restrict_ip' && $ipFields;

		push(@$rows, $jitarFields, $testFields, $proctorFields) if $field eq 'assignment_type';
	}

	if (defined $problemID && $forOneUser) {
		my $problemRecord = $userRecord;
		push(
			@$rows,
			$c->include(
				'ContentGenerator/Instructor/ProblemSetDetail/attempts_row',
				problemID     => $problemID,
				problemRecord => $problemRecord
			)
		);
	}

	unshift @$rows, $c->tag('col') x ($forOneUser ? 4 : 3);

	return $c->tag(
		'table',
		class => 'table table-sm table-borderless align-middle font-sm mb-0',
		$rows->join('')
	);
}

# Returns a list of information and HTML widgets for viewing and editing the specified db fields.
# If only the setID is included, it creates a list of set information.
# If the problemID is included, it creates a list of problem information.
sub fieldHTML ($c, $userID, $setID, $problemID, $globalRecord, $userRecord, $field) {
	my $db          = $c->db;
	my @editForUser = $c->param('editForUser');
	my $forUsers    = @editForUser;
	my $forOneUser  = $forUsers == 1;

	return $c->maketext('No data exists for set [_1] and problem [_2]', $setID, $problemID) unless $globalRecord;
	return $c->maketext('No user specific data exists for user [_1]', $userID)
		if $forOneUser && $globalRecord && !$userRecord;

	my %properties = %{ FIELD_PROPERTIES()->{$field} };
	if ($field eq 'problems_per_page') {
		return '' if $c->ce->{test}{maxProblemsPerPage} == 1;
		if ($c->ce->{test}{maxProblemsPerPage} > 1) {
			my $max = $c->ce->{test}{maxProblemsPerPage};
			$properties{type} = [ 1, $max, 1 ];
			$properties{help_text} =
				'A test is broken up into pages with this many problems on each page.  Students can '
				. 'move from page to page without clicking to grade the test, and their temporary answers will be '
				. "saved. The site administrator has capped this setting at $max. If only using 1 problem per page, "
				. 'the student has many pages and may be frustrated trying to reach a particular problem. However, '
				. 'their answers will be saved more frequently as they move from page to page.';
		}
	}

	return '' if $properties{type} eq 'hidden';
	return '' if $properties{override} eq 'one'  && !$forOneUser;
	return '' if $properties{override} eq 'none' && !$forOneUser;
	return '' if $properties{override} eq 'all'  && $forUsers;

	my ($globalValue, $userValue, $blankField) = (undef, undef, '');
	if ($field =~ /:/) {
		# This allows one "select" to set multiple database fields.
		# (Used only by hide_score:hide_score_by_problem, i.e., "Show Scores on Finished Versions".)
		# This is an example of a hack that shouldn't be done. This option should have been implemented with a single
		# database field to begin with.  Too late to change that for backward compatibility.
		my @gVals;
		my @uVals;
		my @bVals;
		for my $f (split(/:/, $field)) {
			push(@gVals, $globalRecord->can($f)              ? $globalRecord->$f : undef);
			push(@uVals, $userRecord && $userRecord->can($f) ? $userRecord->$f   : undef);
			push(@bVals, '');
		}
		# I don't like this, but combining multiple values is a bit messy
		$globalValue = (grep {defined} @gVals) ? join(':', map { $_ // '' } @gVals) : undef;
		$userValue   = (grep {defined} @uVals) ? join(':', map { $_ // '' } @uVals) : undef;
		$blankField  = join(':', @bVals);
	} else {
		$globalValue = $globalRecord->can($field)              ? $globalRecord->$field : undef;
		$userValue   = $userRecord && $userRecord->can($field) ? $userRecord->$field   : undef;
	}

	$globalValue //= '';
	$userValue   //= $blankField;
	if ($globalValue eq '' && defined $properties{default}) {
		$globalValue = $properties{default};
	}

	if ($properties{convertby}) {
		$globalValue = $globalValue / $properties{convertby} if $globalValue;
		$userValue   = $userValue / $properties{convertby}   if $userValue;
	}

	# Check to see if the given value can be overridden.
	my $canOverride = grep { $_ eq $field } (@{ PROBLEM_FIELDS() }, @{ SET_FIELDS() });

	# Determine if this is a set record or problem record.
	my ($recordType, $recordID) = defined $problemID ? ('problem', $problemID) : ('set', $setID);

	my %labels = map { $_ => $c->maketext($properties{labels}{$_}) } keys %{ $properties{labels} // {} };

	# This contains either a text input or a select for changing a given database field.
	my $input = '';

	if ($properties{override} ne 'none') {
		if ($properties{type} eq 'edit' || ref($properties{type}) eq 'ARRAY') {
			if ($field =~ /_date/) {
				$input = $c->tag(
					'div',
					class => 'input-group input-group-sm flatpickr',
					$c->c(
						$c->text_field(
							"$recordType.$recordID.$field",
							$forUsers ? $userValue : $globalValue,
							id    => "$recordType.$recordID.${field}_id",
							class => 'form-control form-control-sm'
								. ($field eq 'open_date' ? ' datepicker-group' : ''),
							placeholder => (
								$forUsers
									&& $canOverride ? $c->maketext('Set Default') : $c->maketext('None Specified')
							),
							data => {
								input      => undef,
								done_text  => $c->maketext('Done'),
								today_text => $c->maketext('Today'),
								now_text   => $c->maketext('Now'),
								locale     => $c->ce->{language},
								timezone   => $c->ce->{siteDefaults}{timezone}
							}
						),
						$c->tag(
							'a',
							class        => 'btn btn-secondary btn-sm',
							data         => { toggle => undef },
							role         => 'button',
							tabindex     => 0,
							'aria-label' => $c->maketext('Pick date and time'),
							$c->tag('i', class => 'fa-solid fa-calendar-alt', 'aria-hidden' => 'true', '')
						)
					)->join('')
				);
			} else {
				my $value = $forUsers ? $userValue : $globalValue;
				$value = $c->ce->{test}{maxProblemsPerPage}
					if ($field eq 'problems_per_page'
						&& $c->ce->{test}{maxProblemsPerPage}
						&& ($value == 0 || $value > $c->ce->{test}{maxProblemsPerPage}));

				my @field_args = (
					id    => "$recordType.$recordID.${field}_id",
					class => 'form-control form-control-sm',
					$field eq 'source_file' ? (dir => 'ltr') : ()
				);
				if ($field eq 'restricted_release') {
					# Only sets that currently exist in the course are valid choices.
					my @setIDs     = sort grep { $_ ne $setID } $db->listGlobalSets;
					my %isSelected = map       { $_ => 1 } split(/\s*,\s*/, $value =~ s/^\s*|\s*$//gr);

					$input = $c->select_field(
						"$recordType.$recordID.$field",
						[
							map {
								[ format_set_name_display($_) => $_, $isSelected{$_} ? (selected => undef) : () ]
							} @setIDs
						],
						id       => "$recordType.$recordID.${field}_id",
						class    => 'form-select form-select-sm',
						multiple => undef,
						size     => (@setIDs ? (@setIDs > 8 ? 8 : scalar(@setIDs)) : 1)
					);
				} elsif ($field eq 'problem_seed') {
					# Insert a randomization button
					$input = $c->tag(
						'div',
						class => 'input-group input-group-sm',
						style => 'min-width: 7rem',
						$c->c(
							$c->number_field("$recordType.$recordID.$field", $value, @field_args, min => 0),
							$c->tag(
								'button',
								type  => 'button',
								class => 'randomize-seed-btn btn btn-sm btn-secondary',
								title => 'randomize',
								data  => {
									seed_input   => "$recordType.$recordID.problem_seed_id",
									status_input => "$recordType.$recordID.status_id"
								},
								$c->tag('i', class => 'fa-solid fa-shuffle')
							)
						)->join('')
					);
				} elsif (ref($properties{type}) eq 'ARRAY') {
					if (ref $properties{labels} eq 'HASH') {
						$input = $c->tag(
							'div',
							class => 'input-group input-group-sm mixed-numeric-select',
							style => 'min-width: 7rem',
							$c->c(
								$c->select_field(
									"$recordType.$recordID.$field",
									[
										$forUsers && $canOverride ? [ $c->maketext('Set Default') => '' ] : (),
										[
											$labels{numeric} => 'numeric',
											$value ne '' && !defined $labels{$value} ? (selected => undef) : ()
										],
										map { [ $labels{$_} => $_, $_ eq $value ? (selected => undef) : () ] }
											@{ $properties{choices} }
									],
									class => 'form-select form-select-sm'
								),
								$c->number_field(
									"$recordType.$recordID.$field", defined $labels{$value} ? '' : $value,
									@field_args,
									min => $properties{type}[0],
									$properties{type}[1] ? (max => $properties{type}[1]) : (),
									step  => $properties{type}[2] || 1,
									style => 'max-width: 4rem'
								)
							)->join('')
						);
					} else {
						$input = $c->number_field(
							"$recordType.$recordID.$field", $value,
							@field_args,
							min => $properties{type}[0],
							$properties{type}[1] ? (max => $properties{type}[1]) : (),
							step => $properties{type}[2] || 1,
							$forUsers && $canOverride ? (placeholder => $c->maketext('Set Default')) : (),
						);
					}
				} else {
					$input = $c->text_field("$recordType.$recordID.$field",
						$value, @field_args,
						$forUsers && $canOverride ? (placeholder => $c->maketext('Set Default')) : ());
				}
			}
		} elsif ($properties{type} eq 'choose') {
			my $value = $forUsers ? $userValue : $globalValue;

			$input = $c->select_field(
				"$recordType.$recordID.$field",
				[
					$forUsers && $userRecord ? [ $c->maketext('Set Default') => '' ] : (),
					map { [
						$labels{$_} => $_,
						$_ eq $value ? (selected => undef) : (),
						$field eq 'assignment_type'
							&& $c->stash->{problemsLocked}
							&& $_ ne $value
							&& $_ !~ /gateway/ ? (disabled => undef) : ()
					] } @{ $properties{choices} }
				],
				id    => "$recordType.$recordID.${field}_id",
				class => 'form-select form-select-sm'
			);
		}
	}

	my $globalDisplayValue =
		$labels{$globalValue}            ? $labels{$globalValue}
		: $field =~ /_date/              ? $c->formatDateTime($globalValue, 'datetime_format_short')
		: $field eq 'restricted_release' ? format_set_name_display($globalValue)
		:                                  $globalValue;

	my @return;

	push @return,
		$c->label_for(
			"$recordType.$recordID.${field}_id",
			$c->maketext($properties{name}),
			class => 'form-label mb-0',
			$forUsers ? (id => "$recordType.$recordID.$field.label") : ()
		);

	push @return,
		$properties{help_text}
		? $c->tag(
			'a',
			class    => 'help-popup',
			role     => 'button',
			tabindex => 0,
			data     => {
				bs_content   => $c->maketext($properties{help_text}),
				bs_placement => 'top',
				bs_toggle    => 'popover'
			},
			$c->c(
				$c->tag('i',    class => 'icon fa-solid fa-question-circle', 'aria-hidden' => 'true'),
				$c->tag('span', class => 'visually-hidden', $c->maketext('[_1] Help', $properties{name}))
			)->join('')
		)
		: '';

	push @return, $input;

	push @return,
		(
			$globalDisplayValue ne ''
			? $c->text_field(
				"$recordType.$recordID.$field.class_value",
				$globalDisplayValue,
				readonly          => undef,
				size              => $properties{size} || 5,
				class             => 'form-control-plaintext form-control-sm',
				'aria-labelledby' => "$recordType.$recordID.$field.label",
				$field =~ /date/ || $field eq 'restricted_release' || $field eq 'source_file' ? (dir => 'ltr') : (),
				data => { class_value => $globalValue }
			)
			: ''
		) if $forUsers;

	return @return;
}

# Return weird fields that are non-native or which are displayed for only some sets.
sub extraSetFields ($c, $userID, $setID, $globalRecord, $userRecord, $forUsers) {
	my $db          = $c->db;
	my $num_columns = 0;

	# Create gateway set fields.
	my $testFields = '';
	if ($globalRecord->assignment_type =~ /gateway/ || !$forUsers) {
		my $testClass = 'gw-test-row' . ($globalRecord->assignment_type =~ /gateway/ ? '' : ' d-none');
		my @gwFields;

		for my $gwfield (@{ GATEWAY_SET_FIELD_ORDER() }) {
			# Don't show template gateway fields when editing set versions.
			next
				if (($gwfield eq "time_interval" || $gwfield eq "versions_per_interval")
					&& ($forUsers && $userRecord->version_id));

			my @fieldData = $c->fieldHTML($userID, $setID, undef, $globalRecord, $userRecord, $gwfield);
			if (@fieldData && defined($fieldData[0]) && $fieldData[0] ne '') {
				$num_columns = @fieldData if @fieldData > $num_columns;
				push(@gwFields,
					$c->tag('tr', class => $testClass, $c->c(map { $c->tag('td', $_) } @fieldData)->join('')));
			}
		}

		$testFields = $c->c(
			$num_columns
			? $c->tag(
				'tr',
				class => "table-primary $testClass",
				$c->tag(
					'th',
					class   => 'p-2',
					scope   => 'colgroup',
					colspan => $num_columns,
					$c->maketext('Test Parameters')
				)
				)
			: '',
			@gwFields
		)->join('');
	}

	# Create jitar set fields.
	my $jitarFields = '';
	if ($globalRecord->assignment_type eq 'jitar' || !$forUsers) {
		my $jitarClass = 'jitar-row' . ($globalRecord->assignment_type eq 'jitar' ? '' : ' d-none');
		my $jthdr      = '';
		my @jtFields;
		for my $jtfield (@{ JITAR_SET_FIELD_ORDER() }) {
			my @fieldData = $c->fieldHTML($userID, $setID, undef, $globalRecord, $userRecord, $jtfield);
			if (@fieldData && defined($fieldData[0]) && $fieldData[0] ne '') {
				$num_columns = @fieldData if (@fieldData > $num_columns);
				push(@jtFields,
					$c->tag('tr', class => $jitarClass, $c->c(map { $c->tag('td', $_) } @fieldData)->join('')));
			}
		}
		$jitarFields = $c->c(
			$num_columns
			? $c->tag(
				'tr',
				class => "table-primary $jitarClass",
				$c->tag(
					'th',
					class   => 'p-2',
					scope   => 'colgroup',
					colspan => $num_columns,
					$c->maketext('Just-In-Time Parameters')
				)
				)
			: '',
			@jtFields
		)->join('');
	}

	# Create proctor test fields.
	my $proctorFields = '';
	if ($globalRecord->assignment_type eq 'proctored_gateway' || !$forUsers) {
		my $proctorClass = "gw-proctor-row" . ($globalRecord->assignment_type eq 'proctored_gateway' ? '' : ' d-none');
		$proctorFields = $c->c(
			$c->tag(
				'tr',
				class => "table-primary $proctorClass",
				$c->tag(
					'th',
					class   => 'p-2',
					scope   => 'colgroup',
					colspan => $num_columns,
					$c->maketext('Proctoring Parameters')
				)
			),
			# Dropdown menu to configure using a grade proctor.
			$c->tag(
				'tr',
				class => $proctorClass,
				$c->c(
					map { $c->tag('td', $_) }
						$c->fieldHTML($userID, $setID, undef, $globalRecord, $userRecord, 'use_grade_auth_proctor')
				)->join('')
			),
			$forUsers ? '' : $c->include(
				'ContentGenerator/Instructor/ProblemSetDetail/restricted_login_proctor_password_row',
				globalRecord => $globalRecord,
				proctorClass => $proctorClass
			)
		)->join('');
	}

	# Figure out what ip selector fields to include.
	my @locations    = sort { $a cmp $b } $db->listLocations;
	my $numLocations = @locations;

	my $ipFields = '';

	if (
		(!defined $userRecord || (defined $userRecord && !$userRecord->version_id))
		&& ((!$forUsers && $globalRecord->restrict_ip && $globalRecord->restrict_ip ne 'No')
			|| ($forUsers && $userRecord->restrict_ip ne 'No'))
		)
	{
		my $ipOverride      = 0;
		my @globalLocations = $db->listGlobalSetLocations($setID);

		# Which ip locations should be selected?
		my %defaultLocations;
		if (!$forUsers || !$db->countUserSetLocations($userID, $setID)) {
			%defaultLocations = map { $_ => 1 } @globalLocations;
		} else {
			%defaultLocations = map { $_ => 1 } $db->listUserSetLocations($userID, $setID);
			$ipOverride       = 1;
		}

		$ipFields = $c->include(
			'ContentGenerator/Instructor/ProblemSetDetail/ip_locations_row',
			forUsers         => $forUsers,
			ipOverride       => $ipOverride,
			locations        => \@locations,
			defaultLocations => \%defaultLocations,
			globalLocations  => \@globalLocations
		);
	}
	return ($testFields, $jitarFields, $ipFields, $numLocations, $proctorFields);
}

# This is a recursive function which displays the tree structure of jitar sets.
# Each child is displayed as a nested ordered list.
sub print_nested_list ($c, $nestedHash) {
	my $output = $c->c;

	# This hash contains information about the problem at this node.  Output the problem row and delete the "id" and
	# "row" keys.  Any remaining keys are references to child nodes which are shown in a sub list via the recursion.
	# Note that the only reason the "id" and "row" keys need to be deleted is because those keys are not numeric for the
	# key sort.
	if (defined $nestedHash->{row}) {
		my $id = delete $nestedHash->{id};
		push(
			@$output,
			$c->tag(
				'li',
				class => 'psd_list_item',
				id    => "psd_list_item_$id",
				$c->c(
					delete $nestedHash->{row},
					$c->tag(
						'ol',
						class => 'sortable-branch collapse',
						id    => "psd_sublist_$id",
						sub {
							my $sub_output = $c->c;
							my @keys       = keys %$nestedHash;
							if (@keys) {
								for (sort { $a <=> $b } @keys) {
									push(@$sub_output, $c->print_nested_list($nestedHash->{$_}));
								}
							}
							return $sub_output->join('');
						}
					)
				)->join('')
			)
		);
	}

	return $output->join('');
}

# Handles rearrangement necessary after changes to problem ordering.
sub handle_problem_numbers ($c, $newProblemNumbers, $db, $setID) {
	# Check to see that everything has a number and if anything was renumbered.
	my $force = 0;
	for my $j (keys %$newProblemNumbers) {
		return ""  if !defined $newProblemNumbers->{$j};
		$force = 1 if $newProblemNumbers->{$j} != $j;
	}

	# we dont do anything unless a problem has been reordered or we were asked to
	return "" unless $force;

	# get problems and store them in a hash.
	# We do this all at once because its not always clear
	# what is overwriting what and when.
	# We try to keep things sane by only getting and storing things
	# which have actually been reordered
	my %problemHash;
	my @setUsers = $db->listSetUsers($setID);
	my %userProblemHash;
	my %problemVersionHash;
	for my $problemVersion ($db->getProblemVersionsWhere({ set_id => $setID })) {
		my $j = $problemVersion->problem_id;
		push(@{ $problemVersionHash{$j} }, $problemVersion)
			if defined $newProblemNumbers->{$j} && $newProblemNumbers->{$j} != $j;
	}

	for my $j (keys %$newProblemNumbers) {
		next if $newProblemNumbers->{$j} == $j;

		$problemHash{$j} = $db->getGlobalProblem($setID, $j);
		die $c->maketext("global [_1] for set [_2] not found.", $j, $setID) unless $problemHash{$j};
		foreach my $user (@setUsers) {
			$userProblemHash{$user}{$j} = $db->getUserProblem($user, $setID, $j);
			warn $c->maketext(
				"UserProblem missing for user=[_1] set=[_2] problem=[_3]. This may indicate database corruption.",
				$user, $setID, $j)
				. "\n"
				unless $userProblemHash{$user}{$j};
		}
	}

	# now go through and move problems around
	# because of the way the reordering works with the draggable
	# js handler we cant have any conflicts or holes
	for my $j (keys %$newProblemNumbers) {
		next if ($newProblemNumbers->{$j} == $j);

		$problemHash{$j}->problem_id($newProblemNumbers->{$j});
		if ($db->existsGlobalProblem($setID, $newProblemNumbers->{$j})) {
			$db->putGlobalProblem($problemHash{$j});
		} else {
			$db->addGlobalProblem($problemHash{$j});
		}

		# now deal with the user sets

		foreach my $user (@setUsers) {

			$userProblemHash{$user}{$j}->problem_id($newProblemNumbers->{$j});
			if ($db->existsUserProblem($user, $setID, $newProblemNumbers->{$j})) {
				$db->putUserProblem($userProblemHash{$user}{$j});
			} else {
				$db->addUserProblem($userProblemHash{$user}{$j});
			}

		}

		for my $problemVersion (@{ $problemVersionHash{$j} // [] }) {
			$problemVersion->problem_id($newProblemNumbers->{$j});
			if ($db->existsProblemVersion(map { $problemVersion->$_ } qw(user_id set_id version_id problem_id))) {
				$db->putProblemVersion($problemVersion);
			} else {
				$db->addProblemVersion($problemVersion);
			}
		}

		# now we need to delete "orphan" problems that were not overwritten by something else
		my $delete = 1;
		foreach my $k (keys %$newProblemNumbers) {
			$delete = 0 if ($j == $newProblemNumbers->{$k});
		}

		if ($delete) {
			$db->deleteGlobalProblem($setID, $j);
		}

	}

	# return a string form of the old problem IDs in the new order (not used by caller, incidentally)
	return join(', ', values %$newProblemNumbers);
}

# Primarily saves any changes into the correct set or problem records (global vs user).
# Also deals with deleting or rearranging problems.
sub initialize ($c) {
	my $db    = $c->db;
	my $ce    = $c->ce;
	my $authz = $c->authz;
	my $user  = $c->authen->{user_id};

	# Make sure these are defined for the templates.
	$c->stash->{headers}             = HEADER_ORDER();
	$c->stash->{field_properties}    = FIELD_PROPERTIES();
	$c->stash->{display_modes}       = WeBWorK::PG::DISPLAY_MODES();
	$c->stash->{unassignedUsers}     = [];
	$c->stash->{problemIDList}       = [];
	$c->stash->{globalProblems}      = {};
	$c->stash->{userProblems}        = {};
	$c->stash->{userProblemVersions} = {};
	$c->stash->{problemsLocked}      = 0;

	return unless ($authz->hasPermissions($user, 'access_instructor_tools'));
	return unless ($authz->hasPermissions($user, 'modify_problem_sets'));

	my $setID             = $c->stash('setID');
	my $editingSetVersion = $c->stash('versionID') // 0;

	$c->stash->{setID}             = $setID;
	$c->stash->{editingSetVersion} = $editingSetVersion;

	my $setRecord = $db->getGlobalSet($setID);
	$c->stash->{setRecord} = $setRecord;
	return unless $setRecord;

	# Problems cannot be added, deleted, or reordered for a test once other users have test versions, since that
	# would change the results of those versions.  Such changes are allowed if the only versions are those of the
	# current user (an instructor working on the test), and those versions are updated with the changes.
	my $problemsLocked = $db->existsSetVersionWhere({ set_id => $setID, user_id => { '!=' => $user } });
	$c->stash->{problemsLocked} = $problemsLocked;

	my @editForUser = $c->param('editForUser');

	my $forUsers = scalar(@editForUser);
	$c->stash->{forUsers} = $forUsers;
	my $forOneUser = $forUsers == 1;
	$c->stash->{forOneUser} = $forOneUser;

	# If editing a versioned set, it only makes sense to edit it for one user.
	return if ($editingSetVersion && !$forOneUser);

	my %properties = %{ FIELD_PROPERTIES() };

	my $error = 0;
	if ($c->param('submit_changes')) {
		my @names = ('open_date', 'due_date', 'answer_date', 'reduced_scoring_date');

		my %dates;
		$dates{$_} =
			($c->param("set.$setID.$_") && $c->param("set.$setID.$_") ne '')
			? $c->param("set.$setID.$_")
			: (!$forUsers || $editingSetVersion ? 0 : $setRecord->$_)
			for @names;

		my ($open_date, $due_date, $answer_date, $reduced_scoring_date) = map { $dates{$_} } @names;

		unless ($open_date && $due_date && $answer_date) {
			$c->addbadmessage($c->maketext(
				'There are errors in the dates. Open Date: [_1] , Close Date: [_2], Answer Date: [_3]',
				map { $_ ? $c->formatDateTime($_, 'datetime_format_short') : $c->maketext('required') }
					($open_date, $due_date, $answer_date)
			));
			$error = 1;
		} else {
			if (
				$ce->{pg}{ansEvalDefaults}{enableReducedScoring}
				&& (
					defined($c->param("set.$setID.enable_reduced_scoring"))
					? $c->param("set.$setID.enable_reduced_scoring")
					: $setRecord->enable_reduced_scoring)
				&& $reduced_scoring_date
				&& ($reduced_scoring_date > $due_date || $reduced_scoring_date < $open_date)
				)
			{
				$c->addbadmessage(
					$c->maketext('The reduced scoring date should be between the open date and close date.'));
				$error = 1;
			}

			if ($due_date < $open_date) {
				$c->addbadmessage($c->maketext('The close date must be on or after the open date.'));
				$error = 1;
			}

			if ($answer_date < $due_date) {
				$c->addbadmessage($c->maketext('Answers cannot be made available until on or after the close date.'));
				$error = 1;
			}
		}
	}

	$c->addbadmessage($c->maketext('No changes were saved!')) if $error;

	if ($c->param('submit_changes') && !$error) {
		my $oldAssignmentType = $setRecord->assignment_type();

		my $lockedChangeRejected = 0;
		if ($problemsLocked
			&& ($c->param('deleteProblem') || $c->param('force_renumber') || $c->param('add_blank_problem')))
		{
			$lockedChangeRejected = 1;
			$c->param($_, undef) for ('deleteProblem', 'force_renumber', 'add_blank_problem');
		}

		# Save general set information (including headers)

		if ($forUsers) {
			# Note that we don't deal with the proctor user fields here, with the assumption that it can't be possible
			# to change them for users.
			# FIXME: This is not the most robust treatment of the problem

			my @userRecords = $db->getUserSetsWhere({ user_id => [@editForUser], set_id => $setID });
			# If editing a set version, we want to edit that instead of the userset, so get it too.
			my $userSet    = $userRecords[0];
			my $setVersion = 0;
			if ($editingSetVersion) {
				$setVersion  = $db->getSetVersion($editForUser[0], $setID, $editingSetVersion);
				@userRecords = ($setVersion);
			}

			for my $record (@userRecords) {
				for my $field (@{ SET_FIELDS() }) {
					next unless canChange($forUsers, $field);

					my @paramValues = $c->param("set.$setID.$field");
					my $param =
						$field eq 'restricted_release'                       ? join(',', grep {$_} @paramValues)
						: (@paramValues > 1 && $paramValues[0] eq 'numeric') ? $paramValues[1]
						:                                                      $paramValues[0];
					if ($param && $param ne '') {
						$param = $param * $properties{$field}->{convertby} if $properties{$field}{convertby};

						# Special case: Does field fill in multiple values?
						if ($field =~ /:/) {
							my @values = split(/:/, $param);
							my @fields = split(/:/, $field);
							for (0 .. $#values) {
								my $f = $fields[$_];
								$record->$f($values[$_]);
							}
						} else {
							$record->$field($param);
						}
					} else {
						if ($field =~ /:/) { $record->$_(undef) for split(/:/, $field) }
						else               { $record->$field(undef) }
					}
				}

				if   ($editingSetVersion) { $db->putSetVersion($record) }
				else                      { $db->putUserSet($record) }
			}

			# Save IP restriction Location information
			# FIXME: it would be nice to have this in the field values hash, so that we don't have to assume that we can
			# override this information for users.

			# Should we allow resetting set locations for set versions?  This requires either putting in a new set of
			# database routines to deal with the versioned setID, or fudging it at this end by manually putting in the
			# versioned ID setID,v#.  Neither of these seems desirable, so for now it's not allowed
			if (!$editingSetVersion) {
				my @selectedLocations = grep { $_ ne '' } $c->param("set.$setID.selected_ip_locations");
				if (@selectedLocations) {
					for my $record (@userRecords) {
						my $userID           = $record->user_id;
						my @userSetLocations = $db->listUserSetLocations($userID, $setID);
						my @addSetLocations;
						my @delSetLocations;
						for my $loc (@selectedLocations) {
							push(@addSetLocations, $loc) if (!grep {/^$loc$/} @userSetLocations);
						}
						for my $loc (@userSetLocations) {
							push(@delSetLocations, $loc) if (!grep {/^$loc$/} @selectedLocations);
						}
						# Update the user set_locations
						for (@addSetLocations) {
							my $Loc = $db->newUserSetLocation;
							$Loc->set_id($setID);
							$Loc->user_id($userID);
							$Loc->location_id($_);
							$db->addUserSetLocation($Loc);
						}
						for (@delSetLocations) {
							$db->deleteUserSetLocation($userID, $setID, $_);
						}
					}
				} else {
					# If no sets were selected, then make sure that there are no set_locations_user entries.
					for my $record (@userRecords) {
						my $userID        = $record->user_id;
						my @userLocations = $db->listUserSetLocations($userID, $setID);
						for (@userLocations) {
							$db->deleteUserSetLocation($userID, $setID, $_);
						}
					}
				}
			}
		} else {
			my $originalOpenDate = $setRecord->open_date;
			my $originalDueDate  = $setRecord->due_date;

			foreach my $field (@{ SET_FIELDS() }) {
				next unless canChange($forUsers, $field);

				my @paramValues = $c->param("set.$setID.$field");
				my $param =
					$field eq 'restricted_release'                       ? join(',', grep {$_} @paramValues)
					: (@paramValues > 1 && $paramValues[0] eq 'numeric') ? $paramValues[1]
					:                                                      $paramValues[0];
				$param = defined $properties{$field}{default} ? $properties{$field}{default} : ''
					unless defined $param && $param ne '';
				if ($properties{$field}->{convertby} && $param) {
					$param = $param * $properties{$field}->{convertby};
				}

				if ($field =~ /:/) {
					my @values = split(/:/, $param);
					my @fields = split(/:/, $field);
					for (my $i = 0; $i < @fields; $i++) {
						my $f = $fields[$i];
						$setRecord->$f($values[$i]);
					}
				} else {
					$setRecord->$field($param);
				}
			}

			# Changing a test that students have started to work into a jitar or homework set is not allowed.
			if ($problemsLocked
				&& $oldAssignmentType ne $setRecord->assignment_type
				&& $setRecord->assignment_type !~ /gateway/)
			{
				$setRecord->assignment_type($oldAssignmentType);
				$c->addbadmessage($c->maketext(
					'Once students have begun working a test, the assignment type can only be changed to "Test" or '
						. '"Proctored Test".'
				));
			}

			$db->putGlobalSet($setRecord);

			if ($ce->{LTIVersion}
				&& $ce->{LTIVersion} eq 'v1p3'
				&& $ce->{LTIGradeMode} eq 'homework'
				&& $ce->{LTI}{v1p3}{autoSyncSetDatesToLMS}
				&& ($originalOpenDate != $setRecord->open_date || $originalDueDate != $setRecord->due_date))
			{
				$c->minion->enqueue(lti_set_date_sync => [$setID], { notes => { courseID => $ce->{courseName} } });
			}

			# Save IP restriction Location information
			if (defined($c->param("set.$setID.restrict_ip")) && $c->param("set.$setID.restrict_ip") ne 'No') {
				my @selectedLocations  = $c->param("set.$setID.selected_ip_locations");
				my @globalSetLocations = $db->listGlobalSetLocations($setID);
				my @addSetLocations    = ();
				my @delSetLocations    = ();
				foreach my $loc (@selectedLocations) {
					push(@addSetLocations, $loc) if (!grep {/^$loc$/} @globalSetLocations);
				}
				foreach my $loc (@globalSetLocations) {
					push(@delSetLocations, $loc) if (!grep {/^$loc$/} @selectedLocations);
				}
				# Update the global set_locations
				foreach (@addSetLocations) {
					my $Loc = $db->newGlobalSetLocation;
					$Loc->set_id($setID);
					$Loc->location_id($_);
					$db->addGlobalSetLocation($Loc);
				}
				foreach (@delSetLocations) {
					$db->deleteGlobalSetLocation($setID, $_);
				}
			} else {
				my @globalSetLocations = $db->listGlobalSetLocations($setID);
				foreach (@globalSetLocations) {
					$db->deleteGlobalSetLocation($setID, $_);
				}
			}

			# Save proctored problem proctor user information
			if ($c->param("set.$setID.restricted_login_proctor_password")
				&& $setRecord->assignment_type eq 'proctored_gateway')
			{
				# In this case add a set-level proctor or update the password.
				my $procID = "set_id:$setID";
				my $pass   = $c->param("set.$setID.restricted_login_proctor_password");
				# Should we carefully check in this case that the user and password exist?  The code in the add stanza
				# is pretty careful to be sure that there's a one-to-one correspondence between the existence of the
				# user and the setting of the set restricted_login_proctor field, so we assume that just checking the
				# latter here is sufficient.
				if ($setRecord->restricted_login_proctor eq 'Yes') {
					if ($pass ne '********') {
						# A new password was submitted. So save it.
						my $dbPass = eval { $db->getPassword($procID) };
						if ($@) {
							$c->addbadmessage($c->maketext(
								'Error getting old set-proctor password from the database: [_1].  '
									. 'No update to the password was done.',
								$@
							));
						} else {
							$dbPass->password(cryptPassword($pass));
							$db->putPassword($dbPass);
						}
					}
				} else {
					$setRecord->restricted_login_proctor('Yes');
					my $procUser = $db->newUser();
					$procUser->user_id($procID);
					$procUser->last_name("Proctor");
					$procUser->first_name("Login");
					$procUser->student_id("loginproctor");
					$procUser->status($ce->status_name_to_abbrevs('Proctor'));
					my $procPerm = $db->newPermissionLevel;
					$procPerm->user_id($procID);
					$procPerm->permission($ce->{userRoles}{login_proctor});
					my $procPass = $db->newPassword;
					$procPass->user_id($procID);
					$procPass->password(cryptPassword($pass));

					eval { $db->addUser($procUser) };
					if ($@) {
						$c->addbadmessage($c->maketext("Error adding set-level proctor: [_1]", $@));
					} else {
						$db->addPermissionLevel($procPerm);
						$db->addPassword($procPass);
					}

					# Set the restricted_login_proctor set field
					$db->putGlobalSet($setRecord);
				}

			} else {
				# If the parameter isn't set, or if the assignment type is not 'proctored_gateway', then ensure that
				# there is no set-level proctor defined.
				if ($setRecord->restricted_login_proctor eq 'Yes') {

					$setRecord->restricted_login_proctor('No');
					$db->deleteUser("set_id:$setID");
					$db->putGlobalSet($setRecord);

				}
			}
		}

		# Save problem information

		my @problemIDs     = map { $_->[1] } $db->listGlobalProblemsWhere({ set_id => $setID }, 'problem_id');
		my @problemRecords = $db->getGlobalProblems(map { [ $setID, $_ ] } @problemIDs);
		foreach my $problemRecord (@problemRecords) {
			my $problemID = $problemRecord->problem_id;
			die $c->maketext("Global problem [_1] for set [_2] not found.", $problemID, $setID) unless $problemRecord;

			if ($forUsers) {
				# Since we're editing for specific users, we don't allow the GlobalProblem record to be altered on that
				# same page So we only need to make changes to the UserProblem record and only then if we are overriding
				# a value in the GlobalProblem record or for fields unique to the UserProblem record.

				my @userIDs = @editForUser;

				my @userProblemRecords;
				if (!$editingSetVersion) {
					@userProblemRecords = $db->getUserProblemsWhere(
						{ user_id => [@userIDs], set_id => $setID, problem_id => $problemID });
				} else {
					## (we know that we're only editing for one user)
					@userProblemRecords =
						($db->getMergedProblemVersion($userIDs[0], $setID, $editingSetVersion, $problemID));
				}

				foreach my $record (@userProblemRecords) {
					my $changed = 0;    # Keep track of changes. If none are made, avoid unnecessary db accesses.

					for my $field (@{ PROBLEM_FIELDS() }) {
						next unless canChange($forUsers, $field);

						my @paramValues = $c->param("problem.$problemID.$field");
						my $param =
							@paramValues > 1 && $paramValues[0] eq 'numeric' ? $paramValues[1] : $paramValues[0];
						if (defined $param && $param ne '') {
							# Protect exploits with source_file
							if ($field eq 'source_file') {
								if ($param =~ /\.\./ || $param =~ /^\//) {
									$c->addbadmessage($c->maketext(
										'Source file paths cannot include .. or start with /: '
											. 'your source file path was modified.'
									));
								}
								$param =~ s|\.\.||g;    # prevent access to files above template
								$param =~ s|^/||;       # prevent access to files above template
							}

							$changed ||= changed($record->$field, $param);
							$record->$field($param);
						} else {
							$changed ||= changed($record->$field, undef);
							$record->$field(undef);
						}
					}

					for my $field (@{ USER_PROBLEM_FIELDS() }) {
						next unless canChange($forUsers, $field);

						my @paramValues = $c->param("problem.$problemID.$field");
						my $param =
							@paramValues > 1 && $paramValues[0] eq 'numeric' ? $paramValues[1] : $paramValues[0];
						$param = defined $properties{$field}{default} ? $properties{$field}{default} : ''
							unless defined $param && $param ne '';

						# Protect exploits with source_file
						if ($field eq 'source_file') {
							if ($param =~ /\.\./ || $param =~ /^\//) {
								$c->addbadmessage($c->maketext(
									'Source file paths cannot include .. or start with /: '
										. 'your source file path was modified.'
								));
							}
							$param =~ s|\.\.||g;    # prevent access to files above template
							$param =~ s|^/||;       # prevent access to files above template
						}

						$changed ||= changed($record->$field, $param);
						$record->$field($param);
					}

					if (!$editingSetVersion) {
						$db->putUserProblem($record) if $changed;
					} else {
						$db->putProblemVersion($record) if $changed;
					}
				}
			} else {
				# Since we're editing for ALL set users, we will make changes to the GlobalProblem record.
				# We may also have instances where a field is unique to the UserProblem record but we want
				# all users to (at least initially) have the same value

				# This only edits a globalProblem record
				my $changed = 0;    # Keep track of changes. If none are made, avoid unnecessary db accesses.
				foreach my $field (@{ PROBLEM_FIELDS() }) {
					next unless canChange($forUsers, $field);

					my @paramValues = $c->param("problem.$problemID.$field");
					my $param = @paramValues > 1 && $paramValues[0] eq 'numeric' ? $paramValues[1] : $paramValues[0];
					$param = defined $properties{$field}{default} ? $properties{$field}{default} : ''
						unless defined $param && $param ne '';

					# Protect exploits with source_file
					if ($field eq 'source_file') {
						if ($param =~ /\.\./ || $param =~ /^\//) {
							$c->addbadmessage($c->maketext(
								'Source file paths cannot include .. or start with /: '
									. 'your source file path was modified.'
							));
						}
						$param =~ s|\.\.||g;    # prevent access to files above template
						$param =~ s|^/||;       # prevent access to files above template
					}
					$changed ||= changed($problemRecord->$field, $param);
					$problemRecord->$field($param);
				}
				$db->putGlobalProblem($problemRecord) if $changed;

				# Sometimes (like for status) we might want to change an attribute in the userProblem record for every
				# assigned user.  However, since this data is stored in the UserProblem records, it won't be displayed
				# once its been changed, and if you hit "Save Changes" again it gets erased.  So we'll enforce that
				# there be something worth putting in all the UserProblem records.  This also will make hitting "Save
				# Changes" on the global page MUCH faster.
				my %useful;
				foreach my $field (@{ USER_PROBLEM_FIELDS() }) {
					my $param = $c->param("problem.$problemID.$field");
					$useful{$field} = 1 if defined $param and $param ne "";
				}

				if (keys %useful) {
					my @userProblemRecords = $db->getUserProblemsWhere({ set_id => $setID, problem_id => $problemID });
					foreach my $record (@userProblemRecords) {
						my $changed = 0;    # Keep track of changes. If none are made, avoid unnecessary db accesses.
						foreach my $field (keys %useful) {
							next unless canChange($forUsers, $field);

							my @paramValues = $c->param("problem.$problemID.$field");
							my $param =
								@paramValues > 1 && $paramValues[0] eq 'numeric' ? $paramValues[1] : $paramValues[0];
							$param = defined $properties{$field}{default} ? $properties{$field}{default} : ''
								unless defined $param && $param ne '';
							$changed ||= changed($record->$field, $param);
							$record->$field($param);
						}
						$db->putUserProblem($record) if $changed;
					}
				}
			}
		}

		# Mark the specified problems as correct for all users (not applicable when editing a set version, because this
		# only shows up when editing for users or editing the global set/problem, not for one user)
		for my $problemID ($c->param('markCorrect')) {
			# If the set is not a gateway set, this requires going through the user_problems and resetting their status.
			# If it's a gateway set, then we have to go through every *version* of every user_problem.  It may be that
			# there is an argument for being able to get() all problem versions for all users in one database call.
			# The current code may be slow for large classes.
			if ($setRecord->assignment_type !~ /gateway/) {
				my @userProblemIDs =
					$forUsers
					? (map { [ $_, $setID, $problemID ] } @editForUser)
					: (map { [ $_->[0], $_->[1], $_->[3] ] }
						$db->listUserProblemsWhere({ set_id => $setID, problem_id => $problemID }));
				my @userProblemRecords = $db->getUserProblems(@userProblemIDs);
				foreach my $record (@userProblemRecords) {
					if (defined $record && ($record->status eq "" || $record->status < 1)) {
						$record->status(1);
						$record->attempted(1);
						$db->putUserProblem($record);
					}
				}
			} else {
				my @userIDs = $forUsers ? @editForUser : $db->listProblemUsers($setID, $problemID);
				foreach my $uid (@userIDs) {
					my @versions = $db->listSetVersions($uid, $setID);
					my @userProblemVersionIDs =
						map { [ $uid, $setID, $_, $problemID ] } @versions;
					my @userProblemVersionRecords = $db->getProblemVersions(@userProblemVersionIDs);
					foreach my $record (@userProblemVersionRecords) {
						if (defined $record && ($record->status eq "" || $record->status < 1)) {
							$record->status(1);
							$record->attempted(1);
							$db->putProblemVersion($record);
						}
					}
				}
			}
		}

		# Delete all problems marked for deletion (not applicable when editing for users).
		foreach my $problemID ($c->param('deleteProblem')) {
			$db->deleteGlobalProblem($setID, $problemID);

			# If it is a jitar, then delete all of the child problems.
			if ($setRecord->assignment_type eq 'jitar') {
				my @ids        = $db->listGlobalProblems($setID);
				my @problemSeq = jitar_id_to_seq($problemID);
			ID: foreach my $id (@ids) {
					my @seq = jitar_id_to_seq($id);
					# Check and see if this is a child.
					next unless $#seq > $#problemSeq;
					for (my $i = 0; $i <= $#problemSeq; $i++) {
						next ID unless $seq[$i] == $problemSeq[$i];
					}
					$db->deleteGlobalProblem($setID, $id);
				}

			}
		}

		# Change problem_ids from regular style to jitar style if appropriate.  (Not applicable when editing for users.)
		# This is a very long operation because we are shuffling the whole database around.
		if ($oldAssignmentType ne $setRecord->assignment_type
			&& ($oldAssignmentType eq 'jitar' || $setRecord->assignment_type eq 'jitar'))
		{
			my %newProblemNumbers;
			my @ids = $db->listGlobalProblems($setID);
			my $i   = 1;
			foreach my $id (@ids) {

				if ($setRecord->assignment_type eq 'jitar') {
					$newProblemNumbers{$id} = seq_to_jitar_id(($id));
				} else {
					$newProblemNumbers{$id} = $i;
					$i++;
				}
			}

			# we dont want to confuse the script by changing the problem
			# ids out from under it so remove the params
			foreach my $id (@ids) {
				$c->param("prob_num_$id", undef);
			}

			$c->handle_problem_numbers(\%newProblemNumbers, $db, $setID);
		}

		# Reorder problems

		my %newProblemNumbers;
		my $prevNum = 0;
		my @prevSeq = (0);

		for my $jj (sort { $a <=> $b } $db->listGlobalProblems($setID)) {
			if ($setRecord->assignment_type eq 'jitar') {
				my @idSeq;
				my $id = $jj;

				next unless $c->param('prob_num_' . $id);

				unshift @idSeq, $c->param('prob_num_' . $id);
				while (defined $c->param('prob_parent_id_' . $id)) {
					$id = $c->param('prob_parent_id_' . $id);
					unshift @idSeq, $c->param('prob_num_' . $id);
				}

				$newProblemNumbers{$jj} = seq_to_jitar_id(@idSeq);

			} else {
				$newProblemNumbers{$jj} = $c->param('prob_num_' . $jj);
			}
		}

		if ($problemsLocked) {
			$lockedChangeRejected = 1
				if grep { defined $newProblemNumbers{$_} && $newProblemNumbers{$_} != $_ } keys %newProblemNumbers;
		} elsif (!defined $c->param('undo_changes')) {
			$c->handle_problem_numbers(\%newProblemNumbers, $db, $setID);
		}

		if ($lockedChangeRejected) {
			$c->addbadmessage($c->maketext(
				'Students have begun working this test, so problems can no longer be added, deleted, '
					. 'or reordered. Those changes were not saved.'
			));
		}

		# Make problem numbers consecutive if required
		if ($c->param('force_renumber')) {
			my %newProblemNumbers = ();
			my $prevNum           = 0;
			my @prevSeq           = (0);

			for my $jj (sort { $a <=> $b } $db->listGlobalProblems($setID)) {
				if ($setRecord->assignment_type eq 'jitar') {
					my @idSeq;
					my $id = $jj;

					next unless $c->param('prob_num_' . $id);

					unshift @idSeq, $c->param('prob_num_' . $id);
					while (defined $c->param('prob_parent_id_' . $id)) {
						$id = $c->param('prob_parent_id_' . $id);
						unshift @idSeq, $c->param('prob_num_' . $id);
					}

					# we dont really care about the content of idSeq
					# in this case, just the length
					my $depth = $#idSeq;

					if ($depth <= $#prevSeq) {
						@prevSeq = @prevSeq[ 0 .. $depth ];
						++$prevSeq[-1];
					} else {
						$prevSeq[ $#prevSeq + 1 ] = 1;
					}

					$newProblemNumbers{$jj} = seq_to_jitar_id(@prevSeq);

				} else {
					$prevNum++;
					$newProblemNumbers{$jj} = $prevNum;
				}
			}

			$c->handle_problem_numbers(\%newProblemNumbers, $db, $setID) unless defined $c->param('undo_changes');
		}

		# Add blank problem if needed
		if (defined($c->param("add_blank_problem")) and $c->param("add_blank_problem") == 1) {
			# Get number of problems to add and clean the entry
			my $newBlankProblems = (defined($c->param("add_n_problems"))) ? $c->param("add_n_problems") : 1;
			$newBlankProblems = int($newBlankProblems);
			my $MAX_NEW_PROBLEMS = 20;
			my @ids              = $c->db->listGlobalProblems($setID);

			if ($setRecord->assignment_type eq 'jitar') {
				for (my $i = 0; $i <= $#ids; $i++) {
					my @seq = jitar_id_to_seq($ids[$i]);
					# This strips off the depth 0 problem numbers if its a jitar set
					$ids[$i] = $seq[0];
				}
			}

			my $targetProblemNumber = WeBWorK::Utils::max(@ids);

			if ($newBlankProblems >= 1 && $newBlankProblems <= $MAX_NEW_PROBLEMS) {
				# Make a copy of the blankProblem in the set directory.
				my $newFilePath = "set$setID/" . BLANKPROBLEM;
				eval {
					Mojo::File->new($ce->{webworkFiles}{screenSnippets}{blankProblem})
						->copy_to(surePathToFile($ce->{courseDirs}{templates}, $newFilePath));
				};
				$c->addbadmessage($c->maketext(
					'Cannot write to file "~[TMPL~]/[_1]". Adding blank problems anyway. Note that the problems '
						. 'will not render since the source file will be missing.',
					$newFilePath
				))
					if $@;

				my @problemRecords;
				for my $newProb (1 .. $newBlankProblems) {
					++$targetProblemNumber;
					push(
						@problemRecords,
						addProblemToSet(
							$db, $ce->{problemDefaults},
							setName    => $setID,
							sourceFile => $newFilePath,
							problemID  => $setRecord->assignment_type eq 'jitar'
							? seq_to_jitar_id(($targetProblemNumber))
							: $targetProblemNumber,
						)
					);
					$c->addgoodmessage($c->maketext(
						"Added [_1] to [_2] as problem [_3]",
						$newFilePath, $setID, $targetProblemNumber
					));
				}
				assignProblemsToAllSetUsers($db, @problemRecords);
			} else {
				$c->addbadmessage($c->maketext(
					"Could not add [_1] problems to this set.  The number must be between 1 and [_2]",
					$newBlankProblems, $MAX_NEW_PROBLEMS
				));
			}
		}

		# Sets the specified header to "defaultHeader" so that the default file will get used.
		foreach my $header ($c->param('defaultHeader')) {
			$setRecord->$header("defaultHeader");
		}
	}

	# Check that every user that is being edited has a valid UserSet.
	my @unassignedUsers;
	if (@editForUser) {
		my @assignedUsers;
		for my $ID (@editForUser) {
			if ($db->existsUserSet($ID, $setID)) {
				unshift @assignedUsers, $ID;
			} else {
				unshift @unassignedUsers, $ID;
			}
		}
		@editForUser = sort @assignedUsers;
		$c->param('editForUser', \@editForUser);
	}

	$c->stash->{unassignedUsers} = \@unassignedUsers;

	# Check that if a set version for a user is being edited, that it exists as well
	return if $editingSetVersion && !$db->existsSetVersion($editForUser[0], $setID, $editingSetVersion);

	# Get global problem records for all problems sorted by problem id.
	my @globalProblems = $db->getGlobalProblemsWhere({ set_id => $setID }, 'problem_id');
	$c->stash->{problemIDList}  = [ map { $_->problem_id } @globalProblems ];
	$c->stash->{globalProblems} = { map { $_->problem_id => $_ } @globalProblems };

	# If editing for one user, get user problem records for all problems.  Note that merged problems are not needed.  We
	# have the global problem, the user problem, and for test versions, the problem versions.  Those have everything the
	# merged problem has.  It does take a bit more work to find the merge value from the three.
	if (@editForUser == 1) {
		$c->stash->{userProblems} = { map { $_->problem_id => $_ }
				$db->getUserProblemsWhere({ user_id => $editForUser[0], set_id => $setID }) };

		# If this is a test version, then also get the problem versions for that test version.
		if ($editingSetVersion) {
			$c->stash->{userProblemVersions} = {
				map { $_->problem_id => $_ } $db->getProblemVersionsWhere(
					{ user_id => $editForUser[0], set_id => $setID, version_id => $editingSetVersion }
				)
			};
		}
	}

	# Reset all the parameters dealing with set/problem/header information.  It may not be obvious why this is necessary
	# when saving changes, but when the problems are reordered the param problem.1.source_file needs to be the source
	# file of the problem that is NOW #1 and not the problem that WAS #1.
	for my $param ($c->param) {
		$c->param($param, undef) if $param =~ /^(set|problem|header)\./ && $param !~ /displaymode/;
	}

	# Reset checkboxes that should always be unchecked when the page loads.
	$c->param('deleteProblem',     undef);
	$c->param('markCorrect',       undef);
	$c->param('force_renumber',    undef);
	$c->param('add_blank_problem', undef);

	return;
}

# Helper method for checking if two values are different.
sub changed ($first, $second) {
	return 0 if !defined $first && !defined $second;
	return 1 if !defined $first || !defined $second;
	return 1 if $first ne $second;
	return 0;
}

# Helper method that determines for how many users at a time a field can be changed.
# 	none means it can't be changed for anyone
# 	any means it can be changed for anyone
# 	one means it can ONLY be changed for one at a time. (eg problem_seed)
# 	all means it can ONLY be changed for all at a time. (eg set_header)
sub canChange ($forUsers, $field) {
	my %properties = %{ FIELD_PROPERTIES() };
	my $forOneUser = $forUsers == 1;

	my $howManyCan = $properties{$field}{override};
	return 0 if $howManyCan eq "none";
	return 1 if $howManyCan eq "any";
	return 1 if $howManyCan eq "one" && $forOneUser;
	return 1 if $howManyCan eq "all" && !$forUsers;
	return 0;
}

# Helper method that determines if a file is valid and returns a pretty error message.
sub checkFile ($c, $filePath, $headerType) {
	my $ce = $c->ce;

	return $c->maketext("No source filePath specified") unless $filePath;
	return $c->maketext("Problem source is drawn from a grouping set") if $filePath =~ /^group/;
	return ''                                                          if isExternalSource($filePath);

	if ($filePath eq "defaultHeader") {
		if ($headerType eq 'set_header') {
			$filePath = $ce->{webworkFiles}{screenSnippets}{setHeader};
		} elsif ($headerType eq 'hardcopy_header') {
			$filePath = $ce->{webworkFiles}{hardcopySnippets}{setHeader};
		} else {
			return $c->maketext("Invalid headerType [_1]", $headerType);
		}
	} else {
		# Only filePaths in the template directory can be accessed.
		$filePath = "$ce->{courseDirs}{templates}/$filePath";
	}

	my $fileError;
	return ""                                                if -e $filePath && -f $filePath && -r $filePath;
	return $c->maketext("This source file is not readable!") if -e $filePath && -f $filePath;
	return $c->maketext("This source file is a directory!")  if -d $filePath;
	return $c->maketext("This source file does not exist!") unless -e $filePath;
	return $c->maketext("This source file is not a plain file!");
}

sub userCountMessage ($c, $count, $numUsers) {
	if ($count == 0) {
		return $c->tag('em', $c->maketext('no students'));
	} elsif ($count == $numUsers) {
		return $c->maketext('all students');
	} elsif ($count == 1) {
		return $c->maketext('1 student');
	} elsif ($count > $numUsers || $count < 0) {
		return $c->tag('em', $c->maketext('an impossible number of users: [_1] out of [_2]', $count, $numUsers));
	} else {
		return $c->maketext('[_1] students out of [_2]', $count, $numUsers);
	}
}

sub setCountMessage ($c, $count, $numSets) {
	if ($count == 0) {
		return $c->tag('em', $c->maketext('no sets'));
	} elsif ($count == $numSets) {
		return $c->maketext('all sets');
	} elsif ($count == 1) {
		return $c->maketext('1 set');
	} elsif ($count > $numSets || $count < 0) {
		return $c->tag('em', $c->maketext('an impossible number of sets: [_1] out of [_2]', $count, $numSets));
	} else {
		return $c->maketext('[_1] sets', $count);
	}
}

1;
