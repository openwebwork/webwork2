// sidebar.js

// This script helps to manage the sidebar state when a page loads and the stored state is hidden.
if (window.innerWidth > 768 && localStorage.getItem('WW.site-navigation-hidden') === 'true') {
	document.documentElement.classList.add('site-navigation-initially-hidden', 'no-transition');
}
